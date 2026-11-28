// XDG directory layout for `everos-seekmoon`:
//   - config: ~/.config/everos-seekmoon
//   - data:   ~/.local/share/everos-seekmoon (0600 credentials.json, import-state.json)
//   - cache:  ~/.cache/everos-seekmoon

///|
/// The resolved directory layout.
pub(all) struct Paths {
  config_dir : String
  data_dir : String
  cache_dir : String
}

///|
/// `$XDG_<bucket>_HOME/<app>` when the variable is absolute, else
/// `<fallback>/<app>`. Ignores relative XDG values per the XDG spec.
fn bucket(env_name : String, fallback : String, app : String) -> String {
  let base = match @env.get_env_var(env_name) {
    Some(value) => if value.has_prefix("/") { value } else { fallback }
    None => fallback
  }
  base + "/" + app
}

///|
/// The user's home directory, or a failure naming both variables we accept.
pub fn home() -> String raise {
  match @env.get_env_var("HOME") {
    Some(home) => if !home.is_empty() { return home }
    None => ()
  }
  match @env.get_env_var("USERPROFILE") {
    Some(home) => if !home.is_empty() { return home }
    None => ()
  }
  fail("cannot locate the home directory: set HOME (or USERPROFILE on Windows)")
}

///|
/// Resolve the three directories under `home`.
pub fn Paths::resolve() -> Paths raise {
  let home = home()
  {
    config_dir: bucket("XDG_CONFIG_HOME", home + "/.config", "everos-seekmoon"),
    data_dir: bucket("XDG_DATA_HOME", home + "/.local/share", "everos-seekmoon"),
    cache_dir: bucket("XDG_CACHE_HOME", home + "/.cache", "everos-seekmoon"),
  }
}

///|
/// The local 0600 credential & defaults file.
pub fn Paths::credentials_file(self : Paths) -> String {
  self.data_dir + "/credentials.json"
}

///|
/// The per-session incremental import cursor.
pub fn Paths::import_state_file(self : Paths) -> String {
  self.data_dir + "/import-state.json"
}
