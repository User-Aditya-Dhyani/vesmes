// src/ui/mod.rs
use crate::{app::{App, Focus, Tab}, state::AppState};
use ratatui::prelude::*;
use ratatui::widgets::{Block, Borders, Paragraph, Wrap, List, ListItem, Tabs, Gauge};
use ratatui::layout::{Layout, Constraint, Direction, Rect};

pub mod screens;
use screens::{home::HomeScreen, devices::DevicesScreen};

pub struct Ui {
    pub home: HomeScreen,
    pub devices: DevicesScreen,
}

impl Ui {
    pub fn new() -> Self {
        Self {
            home: HomeScreen::new(),
            devices: DevicesScreen::new(),
        }
    }

    pub fn draw(&mut self, f: &mut Frame, app: &mut App, state: &mut AppState) {
        let size = f.size();

        // top lines: title bar
        let chunks = Layout::default()
            .direction(Direction::Vertical)
            .margin(1)
            .constraints([Constraint::Length(3), Constraint::Min(0), Constraint::Length(3)].as_ref())
            .split(size);

        // Title bar
        let title_block = Block::default().title("mesh-tui").borders(Borders::ALL);
        let title_area = chunks[0];
        f.render_widget(title_block, title_area);

        // Middle area: split into left logs and right main panels
        let main = chunks[1];
        let cols = Layout::default()
            .direction(Direction::Horizontal)
            .constraints([Constraint::Percentage(40), Constraint::Percentage(60)].as_ref())
            .split(main);

        // Left: Logs
        let left = cols[0];
        let log_block = Block::default()
            .title("Logs")
            .borders(Borders::ALL)
            .border_style(if app.focus == Focus::Logs { Style::default().fg(Color::Yellow) } else { Style::default() });
        let max_lines = (left.height.saturating_sub(2)) as usize;
        let start = state.logs.len().saturating_sub(max_lines);
        let items: Vec<ListItem> = state.logs[start..]
            .iter()
            .map(|s| ListItem::new(s.clone()))
            .collect();
        let list = List::new(items).block(log_block);
        f.render_widget(list, left);

        // Right: Top row for quick stats, bottom row for device list / screens
        let right = cols[1];
        let right_rows = Layout::default()
            .direction(Direction::Vertical)
            .constraints([Constraint::Length(6), Constraint::Min(0)].as_ref())
            .split(right);

        // Top stats row (Network)
        let stats = right_rows[0];
        let gauge_block = Block::default()
            .title("Network / Throughput")
            .borders(Borders::ALL)
            .border_style(if app.focus == Focus::Network { Style::default().fg(Color::Yellow) } else { Style::default() });

        // make a fake progress from spinner_phase (static until backend)
        let progress = ((state.spinner_phase % 100) as f64) / 100.0;
        let gauge = Gauge::default()
            .block(gauge_block)
            .ratio(progress)
            .label(format!("TX {} RX {}", 240, 100));
        f.render_widget(gauge, stats);

        // Bottom: show active tab content. Devices list occupies this area.
        let content = right_rows[1];
        let content_chunks = Layout::default()
            .direction(Direction::Vertical)
            .constraints([Constraint::Length(3), Constraint::Min(0)].as_ref())
            .split(content);

        // Tab headers (render simple)
        let titles = ["Home", "Devices"];
        let tabs = Tabs::new(titles.iter().map(|t| Line::from(*t)).collect::<Vec<_>>())
            .select(match app.active_tab { Tab::Home => 0, Tab::Devices => 1 })
            .block(Block::default().borders(Borders::ALL).title("Pages"));
        f.render_widget(tabs, content_chunks[0]);

        // Actual content area
        let content_area = content_chunks[1];

        match app.active_tab {
            Tab::Home => {
                // render home screen inside content_area
                let block = Block::default().borders(Borders::ALL).title("Home");
                f.render_widget(block, content_area);
                // delegate to home screen to render inner content
                let inner = Rect { x: content_area.x + 1, y: content_area.y + 1, width: content_area.width.saturating_sub(2), height: content_area.height.saturating_sub(2) };
                self.home.draw(f, inner, state, 0.0);
            }
            Tab::Devices => {
                // Draw devices list block
                let block = Block::default().borders(Borders::ALL).title("Devices")
                    .border_style(if app.focus == Focus::DevicesList { Style::default().fg(Color::Yellow) } else { Style::default() });
                f.render_widget(block, content_area);

                // inner devices area
                let inner = Rect { x: content_area.x + 1, y: content_area.y + 1, width: content_area.width.saturating_sub(2), height: content_area.height.saturating_sub(2) };

                // render device table/list
                self.draw_devices_list(f, inner, app, state);
            }
        }

        // bottom help/footer
        let footer = chunks[2];
        let footer_block = Block::default().borders(Borders::ALL).title("Help");
        let help_text = vec![
            Line::from("Tab: cycle focus • Up/Down: navigate • Enter: activate • q: quit"),
            Line::from("1: Home • 2: Devices • Space: toggle loading"),
        ];
        let footer_para = Paragraph::new(help_text).block(footer_block);
        f.render_widget(footer_para, footer);
    }

    fn draw_devices_list(&mut self, f: &mut Frame, area: Rect, app: &mut App, state: &mut AppState) {
        // create ListItems from known_devices
        let items: Vec<ListItem> = state.persistent.known_devices.iter().map(|d| {
            ListItem::new(d.as_str())
        }).collect();

        // slice window (simple scrolling)
        let height = area.height as usize;
        let scroll = app.devices_scroll;
        let visible = items.iter().skip(scroll).take(height).cloned().collect::<Vec<_>>();

        // highlight selected with style
        let mut list = List::new(visible).block(Block::default());
        // We will render items ourselves to highlight selection
        let mut y = 0u16;
        for (idx, item_text) in state.persistent.known_devices.iter().enumerate().skip(scroll).take(height) {
            let r = Rect { x: area.x, y: area.y + y, width: area.width, height: 1 };
            let mut line = item_text.clone();
            if idx == app.devices_selected {
                // selected
                let p = Paragraph::new(Line::from(format!("> {}", line))).block(Block::default()).style(Style::default().fg(Color::Black).bg(Color::Yellow));
                let _ = f.render_widget(p, r);
            } else {
                let p = Paragraph::new(Line::from(format!("  {}", line)));
                let _ = f.render_widget(p, r);
            }
            y += 1;
        }
    }
}

