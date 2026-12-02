use axum::http::HeaderMap;

pub fn locale_from_headers(headers: &HeaderMap, fallback: &str) -> String {
    headers
        .get("accept-language")
        .and_then(|value| value.to_str().ok())
        .and_then(|value| value.split(',').next())
        .map(|value| value.trim())
        .filter(|value| !value.is_empty())
        .map(normalize_locale)
        .unwrap_or_else(|| fallback.to_string())
}

pub fn normalize_locale(locale: &str) -> String {
    let lower = locale.to_ascii_lowercase();
    if lower.starts_with("en") {
        "en".to_string()
    } else if lower.starts_with("es") {
        "es-MX".to_string()
    } else {
        "pt-BR".to_string()
    }
}
