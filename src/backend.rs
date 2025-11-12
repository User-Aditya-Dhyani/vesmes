use tokio::{
    io::{AsyncBufReadExt, BufReader},
    process::{Child, Command},
    sync::mpsc,
};
use std::process::Stdio;

#[derive(Debug)]
pub enum MeshCommand {
    Run(String),
    Quit,
}

#[derive(Debug)]
pub enum MeshEvent {
    Output(String),
    Error(String),
}

pub struct MeshBackend {
    rx: mpsc::UnboundedReceiver<MeshCommand>,
    tx: mpsc::UnboundedSender<MeshEvent>,
    child: Option<Child>,
}

impl MeshBackend {
    pub fn new(
        rx: mpsc::UnboundedReceiver<MeshCommand>,
        tx: mpsc::UnboundedSender<MeshEvent>,
    ) -> Self {
        Self { rx, tx, child: None }
    }

    pub async fn run(&mut self) -> anyhow::Result<()> {
        while let Some(cmd) = self.rx.recv().await {
            match cmd {
                MeshCommand::Quit => {
                    if let Some(mut c) = self.child.take() {
                        let _ = c.kill().await;
                    }
                    break;
                }
                MeshCommand::Run(arg) => {
                    self.spawn_client(arg).await?;
                }
            }
        }
        Ok(())
    }

    async fn spawn_client(&mut self, arg: String) -> anyhow::Result<()> {
        let mut child = Command::new("mesh-cfgclient")
            .arg("--ctl")
            .arg("/var/run/meshctl")
            .args(arg.split_whitespace())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn()?;

        let stdout = child.stdout.take().unwrap();
        let stderr = child.stderr.take().unwrap();

        let tx_out = self.tx.clone();
        let tx_err = self.tx.clone();

        // read stdout asynchronously
        tokio::spawn(async move {
            let mut reader = BufReader::new(stdout).lines();
            while let Ok(Some(line)) = reader.next_line().await {
                let _ = tx_out.send(MeshEvent::Output(line));
            }
        });

        // read stderr asynchronously
        tokio::spawn(async move {
            let mut reader = BufReader::new(stderr).lines();
            while let Ok(Some(line)) = reader.next_line().await {
                let _ = tx_err.send(MeshEvent::Error(line));
            }
        });

        self.child = Some(child);
        Ok(())
    }
}

