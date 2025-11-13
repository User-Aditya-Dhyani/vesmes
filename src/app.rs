// src/app.rs
use crate::state::AppState;
use crossterm::event::KeyEvent;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Tab {
    Home,
    Devices,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Focus {
    DevicesList,
    Logs,
    Network,
    None,
}

pub struct App {
    pub active_tab: Tab,

    // animation (kept minimal for now)
    pub tab_anim: f32,
    pub tab_anim_speed: f32,
    pub tab_target: Tab,
    pub input_locked: bool,
    pub loading: bool,

    // UI focus/navigation
    pub focus: Focus,
    pub devices_selected: usize,
    pub devices_scroll: usize,
}

impl App {
    pub fn new() -> Self {
        Self {
            active_tab: Tab::Home,
            tab_anim: 0.0,
            tab_anim_speed: 0.18,
            tab_target: Tab::Home,
            input_locked: false,
            loading: false,
            focus: Focus::DevicesList,
            devices_selected: 0,
            devices_scroll: 0,
        }
    }

    pub fn next_tab(&mut self) {
        if self.input_locked || self.tab_anim > 0.0 {
            return;
        }
        let next = match self.active_tab {
            Tab::Home => Tab::Devices,
            Tab::Devices => Tab::Home,
        };
        self.start_tab_anim(next);
    }

    pub fn prev_tab(&mut self) {
        self.next_tab()
    }

    fn start_tab_anim(&mut self, target: Tab) {
        if target == self.active_tab {
            return;
        }
        self.tab_target = target;
        self.tab_anim = 0.0001;
    }

    /// Handle keys at app-level.
    pub fn on_key(&mut self, key: KeyEvent, state: &mut AppState) {
        if self.input_locked {
            return;
        }

        match key.code {
            crossterm::event::KeyCode::Tab => {
                // rotate focus order
                self.focus = match self.focus {
                    Focus::DevicesList => Focus::Logs,
                    Focus::Logs => Focus::Network,
                    Focus::Network => Focus::DevicesList,
                    Focus::None => Focus::DevicesList,
                };
            }
            crossterm::event::KeyCode::Up => {
                match self.focus {
                    Focus::DevicesList => {
                        if self.devices_selected > 0 {
                            self.devices_selected -= 1;
                            if self.devices_selected < self.devices_scroll {
                                self.devices_scroll = self.devices_selected;
                            }
                        }
                    }
                    Focus::Logs => {
                        state.spinner_phase = state.spinner_phase.wrapping_add(1);
                    }
                    _ => {}
                }
            }
            crossterm::event::KeyCode::Down => {
                match self.focus {
                    Focus::DevicesList => {
                        let total = state.persistent.known_devices.len();
                        if total > 0 && self.devices_selected + 1 < total {
                            self.devices_selected += 1;
                            if self.devices_selected >= self.devices_scroll + 10 {
                                self.devices_scroll = self.devices_selected.saturating_sub(9);
                            }
                        }
                    }
                    Focus::Logs => {}
                    _ => {}
                }
            }
            crossterm::event::KeyCode::Enter => {
                match self.focus {
                    Focus::DevicesList => {
                        if let Some(name) = state.persistent.known_devices.get(self.devices_selected) {
                            state.push_log(format!("Activated device: {}", name));
                        } else {
                            state.push_log("No device selected".to_string());
                        }
                    }
                    Focus::Logs => {
                        state.push_log("Log pane focused (noop)".to_string());
                    }
                    _ => {}
                }
            }
            crossterm::event::KeyCode::Char(' ') => {
                self.loading = !self.loading;
                state.push_log(format!("Loading toggled → {}", self.loading));
            }
            crossterm::event::KeyCode::Char('1') => {
                self.active_tab = Tab::Home;
                state.push_log("Switched to Home".to_string());
            }
            crossterm::event::KeyCode::Char('2') => {
                self.active_tab = Tab::Devices;
                state.push_log("Switched to Devices".to_string());
            }
            _ => {}
        }
    }


    pub fn on_tick(&mut self, _state: &mut AppState) {
        if self.tab_anim > 0.0 {
            self.tab_anim += self.tab_anim_speed;
            if self.tab_anim >= 1.0 {
                self.active_tab = self.tab_target;
                self.tab_anim = 0.0;
            }
        }
    }

    pub fn set_input_locked(&mut self, v: bool) {
        self.input_locked = v;
    }
}

