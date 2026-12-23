//! Synchronous private-file I/O for the native app. The engine cannot name
//! any external file. The callback and context never outlive this call.
use super::{Direction, INVALID, Result, attachment, client, guard, read, read_reply, target_id};
use attachment::document::{BLOCK, Document};
use serde::Deserialize;
use std::{
    ffi::c_void,
    io::{self, Read, Write},
};
use zeroize::Zeroizing;

#[derive(Deserialize)]
#[serde(tag = "op", rename_all = "snake_case", deny_unknown_fields)]
enum Request {
    AttachDocument {
        name: String,
        caption: String,
        size: usize,
        transfer: String,
        #[serde(default, deserialize_with = "read_reply")]
        reply: Option<crate::chat::QuotedText>,
    },
    Document {
        id: String,
        direction: Direction,
        transfer: String,
    },
}

type Callback = unsafe extern "C" fn(*mut c_void, *mut u8, usize) -> i64;

struct Stream {
    call: Callback,
    context: *mut c_void,
}

impl Stream {
    fn invoke(&mut self, bytes: &mut [u8]) -> io::Result<usize> {
        if bytes.is_empty() {
            return Ok(0);
        }
        let count = bytes.len().min(BLOCK);
        // SAFETY: the C caller provided a synchronous callback valid for
        // this call. The pointer never aliases the JSON or history buffers.
        let n = unsafe { (self.call)(self.context, bytes.as_mut_ptr(), count) };
        usize::try_from(n)
            .ok()
            .filter(|n| *n <= count)
            .ok_or_else(|| io::ErrorKind::InvalidData.into())
    }
}

impl Read for Stream {
    fn read(&mut self, bytes: &mut [u8]) -> io::Result<usize> {
        self.invoke(bytes)
    }
}

impl Write for Stream {
    fn write(&mut self, bytes: &[u8]) -> io::Result<usize> {
        self.invoke(&mut Zeroizing::new(
            bytes[..bytes.len().min(BLOCK)].to_vec(),
        ))
    }
    fn flush(&mut self) -> io::Result<()> {
        Ok(())
    }
}

/// # Safety
/// Keep the JSON readable and immutable and the callback and its context
/// valid until return. The callback must not retain any pointer, reenter the
/// engine, unwind, or access beyond the provided buffer. On upload initialize
/// all reported bytes. On export discard the temporary file on every error.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn xau_v3_document(
    handle: i64,
    input: *const u8,
    input_len: usize,
    context: *mut c_void,
    io: Option<Callback>,
) -> i64 {
    guard(|| -> Result<i64> {
        let c = client(handle)?;
        c.live()?;
        if c.group_root || context.is_null() {
            return Err(INVALID);
        }
        let bytes = unsafe { read(input, input_len, 131_072)? };
        let request: Request = serde_json::from_slice(bytes).map_err(|_| INVALID)?;
        let mut stream = Stream {
            call: io.ok_or(INVALID)?,
            context,
        };
        match request {
            Request::AttachDocument {
                name,
                caption,
                size,
                transfer,
                reply,
            } => {
                let request = Document::new(&name, &caption, size, reply)?;
                c.transfers.run(Some(transfer), |job| {
                    c.send_document(
                        request,
                        &mut stream,
                        &mut attachment::ViaTor::new(&c, job),
                        job,
                    )
                })?;
            }
            Request::Document {
                id,
                direction,
                transfer,
            } => {
                let id = target_id(id)?;
                c.transfers.run(Some(transfer), |job| {
                    c.open_document(
                        matches!(direction, Direction::Sent),
                        id,
                        &mut stream,
                        &mut attachment::ViaTor::new(&c, job),
                        job,
                    )
                })?;
            }
        }
        Ok(0)
    })
}
