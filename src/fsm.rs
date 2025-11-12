use std::time::Duration;
use tokio::{sync::mpsc, time::timeout};
use crate::backend::{MeshCommand, MeshEvent};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ProvisionState {
    Idle,
    LinkOpen,
    Capabilities,
    StartProvisioning,
    Configure,
    Done,
    Error,
}

pub struct Provisioner {
    uuid: String,
    pub_addr: String,
    grp_addr: String,
    tx: mpsc::UnboundedSender<MeshCommand>,
    rx: mpsc::UnboundedReceiver<MeshEvent>,
    state: ProvisionState,
}

impl Provisioner {
    pub fn new(
        uuid: String,
        pub_addr: String,
        grp_addr: String,
        tx: mpsc::UnboundedSender<MeshCommand>,
        rx: mpsc::UnboundedReceiver<MeshEvent>,
    ) -> Self {
        Self {
            uuid,
            pub_addr,
            grp_addr,
            tx,
            rx,
            state: ProvisionState::Idle,
        }
    }

    pub async fn run(&mut self) {
        log::info!("Starting provisioning FSM for {}", self.uuid);

        loop {
            match self.state {
                ProvisionState::Idle => {
                    self.tx.send(MeshCommand::Run(format!("pb-adv open {}", self.uuid))).ok();
                    self.wait_for("link opened", ProvisionState::LinkOpen).await;
                }
                ProvisionState::LinkOpen => {
                    self.tx.send(MeshCommand::Run("get-capabilities".into())).ok();
                    self.wait_for("capabilities", ProvisionState::Capabilities).await;
                }
                ProvisionState::Capabilities => {
                    self.tx.send(MeshCommand::Run("start-provisioning".into())).ok();
                    self.wait_for("provisioning complete", ProvisionState::StartProvisioning).await;
                }
                ProvisionState::StartProvisioning => {
                    // configure node
                    self.tx.send(MeshCommand::Run("add-key 0x0001".into())).ok();
                    self.tx.send(MeshCommand::Run(format!("set-pub {} {}", self.uuid, self.pub_addr))).ok();
                    self.tx.send(MeshCommand::Run(format!("set-sub {} {}", self.uuid, self.grp_addr))).ok();
                    self.wait_for("configuration complete", ProvisionState::Configure).await;
                }
                ProvisionState::Configure => {
                    self.tx.send(MeshCommand::Run("close".into())).ok();
                    log::info!("Provisioning done for {}", self.uuid);
                    self.state = ProvisionState::Done;
                }
                ProvisionState::Done => break,
                ProvisionState::Error => {
                    log::error!("FSM error for {}", self.uuid);
                    break;
                }
            }
        }
    }

    async fn wait_for(&mut self, pattern: &str, next: ProvisionState) {
        let pat = pattern.to_lowercase();
        let mut matched = false;

        // 20s timeout per step
        if let Ok(Some(event)) = timeout(Duration::from_secs(20), self.rx.recv()).await {
            if let MeshEvent::Output(line) = event {
                if line.to_lowercase().contains(&pat) {
                    matched = true;
                }
            }
        }

        self.state = if matched { next } else { ProvisionState::Error };
    }
}

