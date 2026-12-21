//! Optional local integration with an ephemeral Python test fixture.
use super::*;
use std::io::{self, Read, Write};
use std::process::{Child, Command, Stdio};

struct FixtureProcess(Child);

impl FixtureProcess {
    fn request(&mut self, mode: u8, context: &[u8], data: &[u8]) -> io::Result<Vec<u8>> {
        let input = self.0.stdin.as_mut().unwrap();
        input.write_all(&[mode])?;
        input.write_all(&(context.len() as u32).to_le_bytes())?;
        input.write_all(&(data.len() as u32).to_le_bytes())?;
        input.write_all(context)?;
        input.write_all(data)?;
        input.flush()?;
        let output = self.0.stdout.as_mut().unwrap();
        let mut size = [0; 4];
        output.read_exact(&mut size)?;
        let size = u32::from_le_bytes(size) as usize;
        if !(1..=MAX_SEALED).contains(&size) {
            return Err(io::ErrorKind::InvalidData.into());
        }
        let mut result = vec![0; size];
        output.read_exact(&mut result)?;
        Ok(result)
    }
}

impl Drop for FixtureProcess {
    fn drop(&mut self) {
        self.0.stdin.take();
        let _ = self.0.wait();
    }
}

impl Protection for &mut FixtureProcess {
    fn seal(&mut self, context: &[u8], plaintext: &[u8]) -> Result<Vec<u8>, ProtectionFailure> {
        self.request(b'S', context, plaintext)
            .map_err(|_| ProtectionFailure)
    }
    fn open(&mut self, context: &[u8], sealed: &[u8]) -> Result<Vec<u8>, ProtectionFailure> {
        self.request(b'O', context, sealed)
            .map_err(|_| ProtectionFailure)
    }
}

#[test]
#[ignore = "optional Python cryptography fixture, synthetic data only"]
fn authenticated_file_roundtrip() {
    let dir = Sandbox::new();
    let outgoing = "z".repeat(MAX_TEXT_BYTES);
    let incoming = "corpo sintético com UTF-8 👋";
    let script =
        PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../lab/storage/aead_fixture.py");
    let mut p = FixtureProcess(
        Command::new(if cfg!(windows) { "python" } else { "python3" })
            .arg("-I")
            .arg(script)
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .spawn()
            .unwrap(),
    );
    {
        let mut l = Ledger::open(FileCheckpoint::create(&dir.0, scope(), &mut p).unwrap()).unwrap();
        l.enqueue_text(ID, &outgoing).unwrap();
        let a = l.begin(ID).unwrap();
        l.finish(&a, Outcome::Accepted).unwrap();
        l.receive_text(ID, incoming).unwrap();
    }
    let path = dir.0.join("current");
    let mut sealed = fs::read(&path).unwrap();
    assert!(!sealed.windows(16).any(|bytes| bytes == ID.0));
    assert!(
        !sealed
            .windows(incoming.len())
            .any(|bytes| bytes == incoming.as_bytes())
    );
    {
        let mut l =
            Ledger::open(FileCheckpoint::existing(&dir.0, scope(), &mut p).unwrap()).unwrap();
        assert_eq!(l.state(ID), Ok(Some(State::Accepted)));
        assert!(!l.receive_text(ID, incoming).unwrap());
        assert!(
            l.history()
                .unwrap()
                .map(|m| m.text)
                .eq([outgoing.as_str(), incoming])
        );
    }
    let other = Scope {
        profile: [4; 16],
        ..scope()
    };
    assert!(Ledger::open(FileCheckpoint::existing(&dir.0, other, &mut p).unwrap()).is_err());
    sealed[12] ^= 1;
    fs::write(&path, &sealed).unwrap();
    assert!(Ledger::open(FileCheckpoint::existing(&dir.0, scope(), &mut p).unwrap()).is_err());
    assert_eq!(fs::read(path).unwrap(), sealed);
}
