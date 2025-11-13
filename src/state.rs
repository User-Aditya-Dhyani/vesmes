use serde::{Deserialize, Serialize};

#[derive(Serialize, Deserialize, Debug, Default)]
pub struct PersistentState {
    // store identifiers or human-readable names as strings for now
    pub known_devices: Vec<String>,
}

#[derive(Default, Debug)]
pub struct AppState {
    // persistent (saved) part
    pub persistent: PersistentState,

    // ephemeral runtime values
    pub spinner_phase: usize,

    // logs for the log pane (most recent appended at end)
    pub logs: Vec<String>,
}

impl AppState {
    pub fn new() -> Self {
        Self {
            persistent: PersistentState::default(),
            spinner_phase: 0,
            logs: Vec::new(),
        }
    }

    pub fn push_log<S: Into<String>>(&mut self, msg: S) {
        self.logs.push(msg.into());
        // cap logs to a reasonable length
        if self.logs.len() > 400 {
            let remove = self.logs.len() - 400;
            self.logs.drain(0..remove);
        }
    }
}

