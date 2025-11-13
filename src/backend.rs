// src/backend.rs
use crate::state::AppState;

/// Minimal backend skeleton. Right now it offers functions the UI can call to
/// "connect" or "scan". All operations are synchronous and return quickly.
/// Replace with async DBus/BlueZ logic later.
pub struct Backend {
    pub connected: bool,
}

impl Backend {
    pub fn new() -> Self {
        Self { connected: false }
    }

    pub fn connect(&mut self, state: &mut AppState) {
        self.connected = true;
        state.push_log("Backend connected (simulated)".to_string());
    }

    pub fn disconnect(&mut self, state: &mut AppState) {
        self.connected = false;
        state.push_log("Backend disconnected (simulated)".to_string());
    }

    pub fn scan_once(&mut self, state: &mut AppState) {
        // Simulate discovering two devices
        state.push_log("Scan started (simulated)".to_string());
        state.persistent.known_devices.push("Lightbulb01".to_string());
        state.persistent.known_devices.push("SensorNode02".to_string());
        state.push_log("Found 2 devices (simulated)".to_string());
    }
}

