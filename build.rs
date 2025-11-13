fn main() {
    // Ask pkg-config for bluez
    if pkg_config::Config::new()
        .atleast_version("5.0")
        .probe("bluez")
        .is_ok()
    {
        println!("cargo:rustc-link-lib=bluetooth");
    } else {
        println!("cargo:warning=BlueZ pkg-config not found; proceeding without linking");
    }
}

