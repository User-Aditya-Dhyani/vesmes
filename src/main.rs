use std::error::Error;
use std::io::{self, Stdout};
use std::time::{Duration, Instant};


use crossterm::event::{self, Event as CEvent, KeyCode, KeyEvent};
use crossterm::terminal::{disable_raw_mode, enable_raw_mode};
use ratatui::backend::CrosstermBackend;
use ratatui::Terminal;


mod app;
mod state;
mod ui;


use app::App;
use state::AppState;
use ui::Ui;

mod backend;
use backend::Backend;

fn main() -> Result<(), Box<dyn Error>> {
// Setup terminal
enable_raw_mode()?;
let mut stdout = io::stdout();
crossterm::execute!(stdout, crossterm::terminal::EnterAlternateScreen)?;
crossterm::execute!(stdout, crossterm::cursor::Hide)?;
let backend = CrosstermBackend::new(stdout);
let mut terminal = Terminal::new(backend)?;


// App state
let mut state = AppState::new();
let tick_rate = Duration::from_millis(80);
let mut last_tick = Instant::now();


// App logic / UI wiring
let mut app = App::new();
let mut ui = Ui::new();

let mut backend = Backend::new();
backend.connect(&mut state); // remains "simulated connected", but you said static until backend connects; use if you want auto-connect
// or don't call connect() yet so UI stays static until user triggers


// Event loop
loop {
terminal.draw(|f| ui.draw(f, &mut app, &mut state))?;


let timeout = tick_rate
.checked_sub(last_tick.elapsed())
.unwrap_or_else(|| Duration::from_secs(0));


if event::poll(timeout)? {
if let CEvent::Key(key) = event::read()? {
// Global key handling
match key {
KeyEvent { code: KeyCode::Char('q'), .. } => break,
KeyEvent { code: KeyCode::Tab, .. } => app.next_tab(),
KeyEvent { code: KeyCode::BackTab, .. } => app.prev_tab(),
other => app.on_key(other, &mut state),
}
}
}


if last_tick.elapsed() >= tick_rate {
app.on_tick(&mut state);
last_tick = Instant::now();
}
}


// Restore terminal
disable_raw_mode()?;
crossterm::execute!(terminal.backend_mut(), crossterm::cursor::Show)?;
crossterm::execute!(terminal.backend_mut(), crossterm::terminal::LeaveAlternateScreen)?;
terminal.show_cursor()?;


Ok(())
}
