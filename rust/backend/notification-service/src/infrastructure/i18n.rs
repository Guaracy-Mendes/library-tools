pub fn normalize_locale(locale: Option<&str>) -> &'static str {
    match locale.unwrap_or("pt-BR").to_ascii_lowercase().as_str() {
        "en" | "en-us" => "en",
        "es" | "es-mx" => "es-MX",
        _ => "pt-BR",
    }
}

pub fn translate(key: &str, locale: Option<&str>) -> String {
    let locale = normalize_locale(locale);
    rust_i18n::t!(key, locale = locale).into_owned()
}
