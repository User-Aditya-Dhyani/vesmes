use ratatui::prelude::*;
use ratatui::widgets::{Block, Borders, Paragraph, Wrap};
use crate::state::AppState;

pub struct DevicesScreen;

impl DevicesScreen {
    pub fn new() -> Self {
        Self
    }

    pub fn draw(&mut self, f: &mut Frame, area: Rect, state: &mut AppState, anim: f32) {
        let block = Block::default().title("Devices").borders(Borders::ALL);
        let mut lines = Vec::new();

        lines.push(Line::from(format!("Device list ({} known):", state.persistent.known_devices.len())));
        for dev in &state.persistent.known_devices {
            lines.push(Line::from(format!("- {}", dev)));
        }

        if anim > 0.0 {
            lines.push(Line::from(format!("Loading {:.1}%", anim * 100.0)));
        }

        let paragraph = Paragraph::new(lines)
            .wrap(Wrap { trim: true })
            .block(block);

        f.render_widget(paragraph, area);
    }
}

