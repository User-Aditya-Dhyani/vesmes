use std::io::{self, Stdout};
use std::time::Duration;
use ratatui::{
    backend::CrosstermBackend,
    Terminal,
    widgets::{Block, Borders, Paragraph, List, ListItem},
    layout::{Constraint, Direction, Layout},
    text::{Span, Spans},
    style::{Style, Color},
};
use crossterm::{
    event::{self, Event, KeyCode},
    terminal::{enable_raw_mode, disable_raw_mode, EnterAlternateScreen, LeaveAlternateScreen},
    execute,
};
use tokio::sync::mpsc;
use crate::backend::{MeshCommand, MeshEvent};
use crate::fsm::Provisioner;

#[derive(Default)]
pub struct Device {
    pub name: String,
    pub uuid: String,
    pub provisioned: bool,
}

pub struct MeshTui {
    terminal: Terminal<CrosstermBackend<Stdout>>,
    cmd_tx: mpsc::UnboundedSender<MeshCommand>,
    event_rx: mpsc::UnboundedReceiver<MeshEvent>,
    devices: Vec<Device>,
    logs: Vec<String>,
    selected_index: usize,
}

impl MeshTui {
    pub fn new(
        cmd_tx: mpsc::UnboundedSender<MeshCommand>,
        event_rx: mpsc::UnboundedReceiver<MeshEvent>,
    ) -> anyhow::Result<Self> {
        enable_raw_mode()?;
        let mut stdout = io::stdout();
        execute!(stdout, EnterAlternateScreen)?;
        let backend = CrosstermBackend::new(stdout);
        let terminal = Terminal::new(backend)?;
        Ok(Self {
            terminal,
            cmd_tx,
            event_rx,
            devices: Vec::new(),
            logs: Vec::new(),
            selected_index: 0,
        })
    }

    pub async fn run(&mut self) -> anyhow::Result<()> {
        loop {
            // Draw layout
            self.terminal.draw(|f| {
                let size = f.size();
                let chunks = Layout::default()
                    .direction(Direction::Vertical)
                    .margin(1)
                    .constraints([
                        Constraint::Length(1),
                        Constraint::Min(10),
                        Constraint::Length(3),
                    ].as_ref())
                    .split(size);

                // Title
                let title = Paragraph::new("Bluetooth Mesh TUI — [s] Scan, [p/Enter] Provision, [q] Quit")
                    .block(Block::default().borders(Borders::ALL));
                f.render_widget(title, chunks[0]);

                // Split horizontally: devices + logs
                let body = Layout::default()
                    .direction(Direction::Horizontal)
                    .constraints([Constraint::Percentage(40), Constraint::Percentage(60)].as_ref())
                    .split(chunks[1]);

                // Devices
                let device_items: Vec<ListItem> = self.devices.iter().enumerate().map(|(i, d)| {
                    let selected = i == self.selected_index;
                    let mut text = format!("{} ({})", d.name, d.uuid);
                    if d.provisioned { text.push_str(" [P]"); }
                    let style = if selected {
                        Style::default().fg(Color::Yellow)
                    } else {
                        Style::default()
                    };
                    ListItem::new(text).style(style)
                }).collect();
                let devices = List::new(device_items)
                    .block(Block::default().borders(Borders::ALL).title("Discovered Devices"));
                f.render_widget(devices, body[0]);

                // Logs
                let lines: Vec<Spans> = self.logs.iter().rev().take(20).rev().map(|l| Spans::from(Span::raw(l.clone()))).collect();
                let log_widget = Paragraph::new(lines)
                    .block(Block::default().borders(Borders::ALL).title("Log Output"));
                f.render_widget(log_widget, body[1]);

                // Footer
                let footer = Paragraph::new("[S] Scan   [P] Provision   [↑↓] Navigate   [Q] Quit")
                    .block(Block::default().borders(Borders::ALL));
                f.render_widget(footer, chunks[2]);
            })?;

            tokio::select! {
                Ok(true) = Self::handle_input(self, &self.cmd_tx) => break,
                Some(event) = self.event_rx.recv() => {
                    match event {
                        MeshEvent::Output(line) => {
                            // Parse devices during scan
                            if line.contains("UUID") && line.contains("Device") {
                                let parts: Vec<_> = line.split_whitespace().collect();
                                if parts.len() >= 4 {
                                    self.devices.push(Device {
                                        name: parts[1].to_string(),
                                        uuid: parts[3].to_string(),
                                        provisioned: false,
                                    });
                                }
                            }
                            self.logs.push(line);
                        },
                        MeshEvent::Error(e) => self.logs.push(format!("[ERROR] {e}")),
                    }
                }
            }
        }
        Ok(())
    }

    async fn handle_input(&mut self, cmd_tx: &mpsc::UnboundedSender<MeshCommand>) -> io::Result<bool> {
        if event::poll(Duration::from_millis(100))? {
            if let Event::Key(key) = event::read()? {
                match key.code {
                    KeyCode::Char('q') => {
                        let _ = cmd_tx.send(MeshCommand::Quit);
                        return Ok(true);
                    }
                    KeyCode::Char('s') => {
                        let _ = cmd_tx.send(MeshCommand::Run("discover".into()));
                        self.logs.push("[ACTION] Scanning started...".into());
                    }
                    KeyCode::Char('p') | KeyCode::Enter => {
                        if let Some(dev) = self.devices.get(self.selected_index) {
                            let (fsm_tx, fsm_rx) = mpsc::unbounded_channel();
                            let mut provisioner = Provisioner::new(
                                dev.uuid.clone(),
                                "C000".into(),
                                "C100".into(),
                                cmd_tx.clone(),
                                fsm_rx,
                            );
                            self.logs.push(format!("[FSM] Starting provisioning for {}", dev.uuid));
                            tokio::spawn(async move {
                                provisioner.run().await;
                            });
                        }
                    }
                    KeyCode::Up => {
                        if self.selected_index > 0 { self.selected_index -= 1; }
                    }
                    KeyCode::Down => {
                        if self.selected_index + 1 < self.devices.len() {
                            self.selected_index += 1;
                        }
                    }
                    _ => {}
                }
            }
        }
        Ok(false)
    }
}

impl Drop for MeshTui {
    fn drop(&mut self) {
        disable_raw_mode().ok();
        execute!(io::stdout(), LeaveAlternateScreen).ok();
    }
}

