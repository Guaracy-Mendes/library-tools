//! What this service exposes, for deployments that use it as the OIDC front of Keycloak (every option defaults to the
//! original behaviour):
//!
//! - `PASSWORD_LOGIN_ENABLED` (default true): the password-grant API (`/auth/login`, refresh, logout, registration and
//!   password reset). A browser/app redirect-based deployment turns it off.
//! - `MANAGEMENT_API_ENABLED` (default true): the tenant management API under `/iam`.
//! - `CORS_ENABLED` (default true): the permissive CORS layer. Keycloak answers CORS itself per client, so a proxy in
//!   front of it should not add a second `Access-Control-Allow-Origin`.
//! - `PROXY_ALLOWED_REALMS` (comma-separated, default empty = all): realms the Keycloak proxy serves; requests for any
//!   other realm get 404.
//! - `PROXY_BLOCK_PASSWORD_GRANT_REALMS` (comma-separated, default empty = none): on these realms' token endpoints the
//!   proxy refuses `grant_type=password` with the OAuth `unauthorized_client` error, in addition to the clients' own
//!   settings. Realms not listed (for example an administration realm used by bootstrap tooling) are unaffected.
use std::sync::OnceLock;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Exposure {
    pub password_login: bool,
    pub management_api: bool,
    pub cors: bool,
    pub allowed_realms: Vec<String>,
    pub block_password_grant_realms: Vec<String>,
}

impl Default for Exposure {
    fn default() -> Self {
        Self {
            password_login: true,
            management_api: true,
            cors: true,
            allowed_realms: Vec::new(),
            block_password_grant_realms: Vec::new(),
        }
    }
}

fn list(name: &str) -> Vec<String> {
    std::env::var(name)
        .unwrap_or_default()
        .split(',')
        .map(str::trim)
        .filter(|realm| !realm.is_empty())
        .map(str::to_owned)
        .collect()
}

fn flag(name: &str, default: bool) -> bool {
    match std::env::var(name) {
        Ok(value) => matches!(
            value.trim().to_ascii_lowercase().as_str(),
            "1" | "true" | "yes"
        ),
        Err(_) => default,
    }
}

impl Exposure {
    pub fn from_env() -> Self {
        let defaults = Self::default();
        Self {
            password_login: flag("PASSWORD_LOGIN_ENABLED", defaults.password_login),
            management_api: flag("MANAGEMENT_API_ENABLED", defaults.management_api),
            cors: flag("CORS_ENABLED", defaults.cors),
            allowed_realms: list("PROXY_ALLOWED_REALMS"),
            block_password_grant_realms: list("PROXY_BLOCK_PASSWORD_GRANT_REALMS"),
        }
    }

    /// The realm a Keycloak path addresses, if any (`/realms/{r}/...`, `/admin/realms/{r}...`, `/admin/{r}/console`).
    pub fn realm_of(path: &str) -> Option<&str> {
        let mut segments = path.trim_start_matches('/').split('/');
        match (segments.next(), segments.next(), segments.next()) {
            (Some("realms"), Some(realm), _) if !realm.is_empty() => Some(realm),
            (Some("admin"), Some("realms"), Some(realm)) if !realm.is_empty() => Some(realm),
            (Some("admin"), Some(realm), Some("console")) if !realm.is_empty() => Some(realm),
            _ => None,
        }
    }

    pub fn realm_allowed(&self, path: &str) -> bool {
        match Self::realm_of(path) {
            Some(realm) => {
                self.allowed_realms.is_empty() || self.allowed_realms.iter().any(|r| r == realm)
            }
            None => true,
        }
    }

    /// True for a listed realm's token-endpoint request whose form body asks for the resource-owner password grant.
    pub fn refuses_password_grant(&self, path: &str, body: &[u8]) -> bool {
        Self::realm_of(path)
            .is_some_and(|realm| self.block_password_grant_realms.iter().any(|r| r == realm))
            && path
                .split('?')
                .next()
                .unwrap_or(path)
                .ends_with("/protocol/openid-connect/token")
            && serde_urlencoded::from_bytes::<Vec<(String, String)>>(body)
                .map(|pairs| {
                    pairs
                        .iter()
                        .any(|(key, value)| key == "grant_type" && value == "password")
                })
                .unwrap_or(false)
    }
}

pub fn current() -> &'static Exposure {
    static CURRENT: OnceLock<Exposure> = OnceLock::new();
    CURRENT.get_or_init(Exposure::from_env)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn defaults_keep_the_original_behaviour() {
        let exposure = Exposure::default();
        assert!(exposure.password_login && exposure.management_api && exposure.cors);
        assert!(exposure.realm_allowed("/realms/anything/protocol/openid-connect/certs"));
        assert!(!exposure.refuses_password_grant(
            "/realms/x/protocol/openid-connect/token",
            b"grant_type=password"
        ));
    }

    #[test]
    fn realms_are_restricted_when_listed() {
        let exposure = Exposure {
            allowed_realms: vec!["customers".into(), "master".into()],
            ..Exposure::default()
        };
        assert!(exposure.realm_allowed("/realms/customers/.well-known/openid-configuration"));
        assert!(exposure.realm_allowed("/admin/realms/customers/users"));
        assert!(exposure.realm_allowed("/admin/master/console/"));
        assert!(!exposure.realm_allowed("/realms/other/protocol/openid-connect/auth"));
        assert!(!exposure.realm_allowed("/admin/realms/other/users"));
        assert!(
            exposure.realm_allowed("/resources/abc/login/theme.css"),
            "non-realm paths pass"
        );
        assert_eq!(Exposure::realm_of("/realms/"), None);
    }

    #[test]
    fn password_grant_is_refused_only_on_token_endpoints() {
        let exposure = Exposure {
            block_password_grant_realms: vec!["customers".into()],
            ..Exposure::default()
        };
        let token = "/realms/customers/protocol/openid-connect/token";
        assert!(
            !exposure.refuses_password_grant(
                "/realms/master/protocol/openid-connect/token",
                b"grant_type=password"
            ),
            "unlisted realms (administration bootstrap) are unaffected"
        );
        assert!(exposure.refuses_password_grant(
            token,
            b"grant_type=password&client_id=x&username=a&password=b"
        ));
        assert!(!exposure.refuses_password_grant(token, b"grant_type=authorization_code&code=c"));
        assert!(
            !exposure.refuses_password_grant(token, b"grant_type=refresh_token&refresh_token=r")
        );
        assert!(!exposure.refuses_password_grant(
            "/realms/customers/login-actions/authenticate",
            b"grant_type=password"
        ));
        assert!(
            !exposure.refuses_password_grant(token, &[0xff, 0xfe]),
            "unparseable bodies pass to Keycloak"
        );
    }
}
