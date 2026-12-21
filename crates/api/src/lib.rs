//! Local-only smoke path for the workspace. No sockets or platform credentials.
pub mod agent;
pub mod chat;
pub mod history;
mod session;

pub use xauxat_domain::Service;
pub use xauxat_storage::Full;
use xauxat_storage::MemoryQueue;
pub use xauxat_storage::delivery;
pub use xauxat_transport::PendingRequest;

#[derive(Default)]
pub struct Outbox {
    queue: MemoryQueue,
}

impl Outbox {
    pub fn enqueue(&mut self, service: Service) -> Result<u64, Full> {
        self.queue.push(service)
    }

    /// Reading pending work neither acknowledges nor transmits it.
    pub fn pending(&self) -> impl Iterator<Item = PendingRequest> + '_ {
        self.queue
            .entries()
            .map(|(id, service)| PendingRequest { id, service })
    }
}
