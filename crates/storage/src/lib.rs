//! Storage contracts, delivery state and the original volatile lab queue.

#![forbid(unsafe_code)]

pub mod delivery;

use xauxat_domain::Service;

#[derive(Debug, Eq, PartialEq)]
pub struct Full;

#[derive(Default)]
pub struct MemoryQueue {
    entries: Vec<Service>,
}

impl MemoryQueue {
    pub const LIMIT: usize = 64;

    pub fn push(&mut self, service: Service) -> Result<u64, Full> {
        if self.entries.len() >= Self::LIMIT {
            return Err(Full);
        }
        self.entries.push(service);
        Ok(self.entries.len() as u64)
    }

    pub fn entries(&self) -> impl Iterator<Item = (u64, Service)> + '_ {
        (1..).zip(self.entries.iter().copied())
    }
}
