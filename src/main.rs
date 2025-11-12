use std::io;
use std::time::{Duration, Instant};

use crossterm::{
    event::{self, DisableMouseCapture, EnableMouseCapture, Event, KeyCode},
    execute,
    terminal::{disable_raw_mode, enable_raw_mode, EnterAlternateScreen, LeaveAlternateScreen},
};
use ratatui::{
    backend::CrosstermBackend,
    layout::{Constraint, Direction, Layout},
    style::{Color, Modifier, Style},
    text::{Line, Span},
    widgets::{Block, Borders, Paragraph, Tabs},
    Frame, Terminal,
};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Tab {
    Home,
    Scan,
    Provision,
    Devices,
}

impl Tab {
    fn titles() -> Vec<&'static str> {
        vec!["Home", "Scan", "Provision", "Devices"]
    }

    fn all() -> Vec<Self> {
        vec![Self::Home, Self::Scan, Self::Provision, Self::Devices]
    }
}

struct App {
    tabs: Vec<Tab>,
    active_tab: usize,
    tick: u64,
    loading: bool,
}

impl App {
    fn new() -> Self {
        Self {
            tabs: Tab::all(),
            active_tab: 0,
            tick: 0,
            loading: false,
        }
    }

    fn next_tab(&mut self) {
        self.active_tab = (self.active_tab + 1) % self.tabs.len();
    }

    fn prev_tab(&mut self) {
        if self.active_tab == 0 {
            self.active_tab = self.tabs.len() - 1;
        } else {
            self.active_tab -= 1;
        }
    }

    fn toggle_loading(&mut self) {
        self.loading = !self.loading;
    }

    fn active_tab_name(&self) -> &'static str {
        Tab::titles()[self.active_tab]
    }
}

fn main() -> color_eyre::Result<()> {
    color_eyre::install()?;
    enable_raw_mode()?;
    let mut stdout = io::stdout();
    execute!(stdout, EnterAlternateScreen, EnableMouseCapture)?;
    let backend = CrosstermBackend::new(stdout);
    let mut terminal = Terminal::new(backend)?;

    let tick_rate = Duration::from_millis(100);
    let mut app = App::new();
    let mut last_tick = Instant::now();

    loop {
        terminal.draw(|f| ui(f, &mut app))?;

        let timeout = tick_rate
            .checked_sub(last_tick.elapsed())
            .unwrap_or_else(|| Duration::from_secs(0));

        if event::poll(timeout)? {
            if let Event::Key(key) = event::read()? {
                match key.code {
                    KeyCode::Char('q') => break,
                    KeyCode::Left => app.prev_tab(),
                    KeyCode::Right => app.next_tab(),
                    KeyCode::Char('l') => app.toggle_loading(),
                    _ => {}
                }
            }
        }

        if last_tick.elapsed() >= tick_rate {
            app.tick += 1;
            last_tick = Instant::now();
        }
    }

    disable_raw_mode()?;
    execute!(
        terminal.backend_mut(),
        LeaveAlternateScreen,
        DisableMouseCapture
    )?;
    terminal.show_cursor()?;
    Ok(())
}

fn ui(f: &mut Frame, app: &mut App) {
    let size = f.size();
    let chunks = Layout::default()
        .direction(Direction::Vertical)
        .margin(1)
        .constraints([Constraint::Length(3), Constraint::Min(0)].as_ref())
        .split(size);

    // Tabs
    let titles = Tab::titles()
        .iter()
        .map(|t| {
            let (first, rest) = t.split_at(1);
            Line::from(vec![
                Span::styled(first, Style::default().fg(Color::Cyan)),
                Span::styled(rest, Style::default().fg(Color::White)),
            ])
        })
        .collect::<Vec<_>>();

    let tabs = Tabs::new(titles)
        .select(app.active_tab)
        .block(Block::default().title("mesh-tui").borders(Borders::ALL))
        .highlight_style(Style::default().fg(Color::Yellow).add_modifier(Modifier::BOLD))
        .divider(Span::styled(" | ", Style::default().fg(Color::DarkGray)));

    f.render_widget(tabs, chunks[0]);

    // Main content
    let active_tab = app.active_tab_name();
    let content = match active_tab {
        "Home" => "Welcome to mesh-tui!\nUse ←/→ to switch tabs.\nPress 'l' to toggle loading animation.",
        "Scan" => "Scanning for BLE mesh devices...",
        "Provision" => "Provisioning node...",
        "Devices" => "Device list will appear here.",
        _ => "Unknown tab.",
    };

    let spinner_chars = ["⠋","⠙","⠹","⠸","⠼","⠴","⠦","⠧","⠇","⠏"];
    let spinner = if app.loading {
        spinner_chars[(app.tick as usize) % spinner_chars.len()]
    } else {
        ""
    };

    let text = format!(
        "{} {}\n\nTick: {}",
        spinner, content, app.tick
    );

    let paragraph = Paragraph::new(text)
        .block(Block::default().title(active_tab).borders(Borders::ALL))
        .style(Style::default().fg(Color::White));

    f.render_widget(paragraph, chunks[1]);
}

