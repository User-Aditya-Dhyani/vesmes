use ratatui::prelude::*;
use ratatui::widgets::{Block, Borders, Paragraph};
use crate::state::AppState;

pub struct HomeScreen;

impl HomeScreen {
    pub fn new() -> Self {
        Self
    }

    pub fn draw(&mut self, f: &mut Frame, area: Rect, _state: &mut AppState, _anim: f32) {
        let block = Block::default()
            .title("Home")
            .borders(Borders::ALL);

        let text = vec![
            Line::from("Welcome to Mesh TUI"),
            Line::from("Press Tab to switch tabs."),
            Line::from("Press q to quit."),
        ];

        let paragraph = Paragraph::new(text).block(block);
        f.render_widget(paragraph, area);
    }
}

