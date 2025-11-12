mod backend;
mod ui;

use backend::{MeshCommand, MeshEvent, MeshRuntime};
use tokio::sync::mpsc;
use ui::MeshTui;

#[tokio::main]
async fn main() -> anyhow::Result<()> {
    // Channel between backend and TUI
    let (cmd_tx, cmd_rx) = mpsc::unbounded_channel::<MeshCommand>();
    let (event_tx, event_rx) = mpsc::unbounded_channel::<MeshEvent>();

    // Spawn backend
    let mut backend = MeshRuntime::new(event_tx.clone())?;
    tokio::spawn(async move {
        if let Err(e) = backend.run(cmd_rx).await {
            eprintln!("[backend] error: {e:?}");
        }
    });

    // Run TUI
    let mut tui = MeshTui::new(cmd_tx, event_rx)?;
    tui.run().await?;

    Ok(())
}

