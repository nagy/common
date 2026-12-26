//! The write half of the store: hand one entry to the Nix daemon.
//!
//! A cache entry is an *input-addressed* store path — its name is the cache's
//! key, not a hash of its contents — and no CLI command can create one:
//! `nix store add` and `nix-store --import` only compute content addresses, and
//! neither takes a path the caller names. A content-addressed file names its
//! path from the bytes, so the request carries that content address instead.
//! The daemon's worker protocol is the only interface that takes a path and its
//! contents separately, so this module speaks that protocol and nothing else.
//!
//! Exactly one operation is implemented: `AddToStoreNar`. A hit reads the store
//! file directly (see [`super::Store::map`](super::Store::map)), so a reader
//! never opens a socket, and this client runs on the cold write path only.
//!
//! The protocol is pinned at minor 18. At that version the NAR travels over the
//! socket unframed, the stderr channel carries nothing but log lines and errors,
//! and `ultimate`, signatures and the content address are already part of the
//! request.

use std::path::PathBuf;
#[cfg(unix)]
use std::{
    io::{self, Read as _, Write as _},
    os::unix::net::UnixStream,
    path::Path,
    time::{Duration, SystemTime, UNIX_EPOCH},
};

#[cfg(unix)]
use hallmark::nar::{file_nar_header, file_nar_trailer};
#[cfg(unix)]
use sha2::{Digest as _, Sha256};
#[cfg(unix)]
use tracing::debug;

use super::{StorePath, WriteError, verify_existing};
#[cfg(unix)]
use crate::digest::hex_digest;

/// First magic number of the handshake, sent by the client.
#[cfg(unix)]
const WORKER_MAGIC_1: u64 = 0x6e69_7863;
/// Second magic number of the handshake, answered by the daemon.
#[cfg(unix)]
const WORKER_MAGIC_2: u64 = 0x6478_696f;
/// Minor version of the worker protocol this client speaks.
#[cfg(unix)]
const PROTOCOL_MINOR: u64 = 18;
/// Wire form of a protocol version: `(major << 8) | minor`.
#[cfg(unix)]
const PROTOCOL_WIRE: u64 = (1 << 8) | PROTOCOL_MINOR;
/// `WorkerProto::Op::AddToStoreNar`.
#[cfg(unix)]
const OP_ADD_TO_STORE_NAR: u64 = 39;
/// A plain log line from the daemon.
#[cfg(unix)]
const STDERR_NEXT: u64 = 0x6f6c_6d67;
/// End of a successful request.
#[cfg(unix)]
const STDERR_LAST: u64 = 0x616c_7473;
/// Structured failure; at protocol 1.18 the payload is a message and a status.
#[cfg(unix)]
const STDERR_ERROR: u64 = 0x6378_7470;
/// State directory Nix uses when `NIX_STATE_DIR` is unset.
#[cfg(unix)]
const DEFAULT_STATE_DIR: &str = "/nix/var/nix";
/// Upper bound for one string field, so a broken peer cannot make us allocate
/// wildly.
#[cfg(unix)]
const MAX_FIELD_LEN: u64 = 64 * 1024 * 1024;
/// Give up rather than block a caller forever on a wedged daemon.
#[cfg(unix)]
const IO_TIMEOUT: Duration = Duration::from_secs(120);

/// Add `contents` as one regular file at `store_path` in the daemon's store,
/// with `content_address` present for a content-addressed path and `None` for
/// an input-addressed one.
///
/// A path that already exists is not an error: two processes may miss on the
/// same key or bytes, and the second write has nothing to do.
///
/// # Errors
///
/// Returns [`WriteError`] when the daemon cannot be reached, speaks another
/// protocol, or rejects the write.
#[cfg(unix)]
pub(super) fn add_file(
    store_path: &StorePath,
    contents: &[u8],
    content_address: Option<&str>,
) -> Result<(), WriteError> {
    add_file_at(&socket_path(), store_path, contents, content_address)
}

/// [`add_file`] against one socket, so a test can answer it without a daemon.
#[cfg(unix)]
fn add_file_at(
    socket: &Path,
    store_path: &StorePath,
    contents: &[u8],
    content_address: Option<&str>,
) -> Result<(), WriteError> {
    if store_path.as_path().is_file() {
        return verify_existing(store_path.as_path(), contents);
    }
    let path = store_path.as_str();
    let archive = Archive::of(contents);

    let mut stream = connect(socket, path)?;
    let mut request = Vec::with_capacity(path.len() + 192);
    archive.write_request(&mut request, path, registration_time(), content_address);
    stream
        .write_all(&request)
        .map_err(|source| WriteError::Daemon { source })?;
    stream
        .flush()
        .map_err(|source| WriteError::Daemon { source })?;
    match finish(&mut stream) {
        // A concurrent writer may have registered the very path we asked for;
        // the bytes decide whether that is a duplicate or a conflict.
        Err(Failure::Rejected(_)) if store_path.as_path().is_file() => {
            verify_existing(store_path.as_path(), contents)
        }
        Err(other) => Err(other.into_write_error(path)),
        Ok(()) => Ok(()),
    }
}

/// A NAR holding one non-executable regular file, as the three pieces the
/// socket sends: the header strings, the payload, and the closing strings.
#[cfg(unix)]
struct Archive<'a> {
    /// Everything before the contents.
    head: Vec<u8>,
    /// The file's bytes, sent as they are.
    contents: &'a [u8],
    /// Everything after the contents.
    tail: Vec<u8>,
}

#[cfg(unix)]
impl<'a> Archive<'a> {
    /// The archive of one file.
    fn of(contents: &'a [u8]) -> Self {
        let len = u64::try_from(contents.len()).unwrap_or(u64::MAX);
        Self {
            head: file_nar_header(len),
            contents,
            tail: file_nar_trailer(len),
        }
    }

    /// The archive's length in bytes, padding included.
    fn len(&self) -> u64 {
        u64::try_from(self.head.len() + self.contents.len() + self.tail.len()).unwrap_or(u64::MAX)
    }

    /// The SHA-256 of the whole archive, as the request announces it.
    fn hash(&self) -> String {
        let mut hasher = Sha256::new();
        hasher.update(&self.head);
        hasher.update(self.contents);
        hasher.update(&self.tail);
        let bytes: [u8; 32] = hasher.finalize().into();
        hex_digest(&bytes)
    }

    /// Append the `AddToStoreNar` request — its fields, then the archive — to
    /// `out`.
    fn write_request(
        &self,
        out: &mut Vec<u8>,
        path: &str,
        registered: u64,
        content_address: Option<&str>,
    ) {
        let hash = self.hash();
        push_u64(out, OP_ADD_TO_STORE_NAR);
        push_string(out, path.as_bytes());
        // No deriver: the entry is not the output of a derivation.
        push_string(out, b"");
        push_string(out, hash.as_bytes());
        // No references: an entry holds plain data, never store paths.
        push_u64(out, 0);
        push_u64(out, registered);
        push_u64(out, self.len());
        // Not ultimate: the collector may drop the entry.
        push_u64(out, 0);
        // No signatures: a trusted client may skip the signature check.
        push_u64(out, 0);
        push_string(out, content_address.unwrap_or("").as_bytes());
        // No repair: repairing is for a path that exists and is wrong.
        push_u64(out, 0);
        // `dontCheckSigs`. An untrusted client has the daemon clear this flag
        // and then check the entry's signatures; an input-addressed write
        // then fails, while a content-addressed path verifies by its content
        // address.
        push_u64(out, 1);
        out.extend_from_slice(&self.head);
        out.extend_from_slice(self.contents);
        out.extend_from_slice(&self.tail);
    }
}

/// Why a write did not happen.
#[cfg(unix)]
#[derive(Debug, derive_more::From)]
enum Failure {
    /// The connection or a message exchange failed.
    #[from]
    Io(io::Error),
    /// The daemon does not speak protocol 1.18.
    Protocol,
    /// The daemon answered the request with an error.
    Rejected(String),
}

#[cfg(unix)]
impl Failure {
    /// Turn the failure into a caller-facing error.
    fn into_write_error(self, path: &str) -> WriteError {
        match self {
            Self::Io(source) => WriteError::Daemon { source },
            Self::Protocol => WriteError::Protocol,
            Self::Rejected(message) => WriteError::Rejected {
                path: path.to_owned(),
                message,
            },
        }
    }
}

/// Path of the daemon's socket, honouring `NIX_STATE_DIR`.
#[cfg(unix)]
fn socket_path() -> PathBuf {
    let state_dir = std::env::var_os("NIX_STATE_DIR")
        .filter(|dir| !dir.is_empty())
        .map_or_else(|| PathBuf::from(DEFAULT_STATE_DIR), PathBuf::from);
    state_dir.join("daemon-socket").join("socket")
}

/// Open a connection and complete the handshake.
#[cfg(unix)]
fn connect(socket: &Path, path: &str) -> Result<UnixStream, WriteError> {
    let mut stream = UnixStream::connect(socket).map_err(|source| WriteError::Connect {
        socket: socket.display().to_string(),
        source,
    })?;
    // A wedged daemon must not hang a caller forever.
    stream
        .set_read_timeout(Some(IO_TIMEOUT))
        .map_err(|source| WriteError::Daemon { source })?;
    stream
        .set_write_timeout(Some(IO_TIMEOUT))
        .map_err(|source| WriteError::Daemon { source })?;
    handshake(&mut stream).map_err(|failure| failure.into_write_error(path))?;
    Ok(stream)
}

/// Negotiate the protocol version, then consume the daemon's opening
/// `STDERR_LAST`.
#[cfg(unix)]
fn handshake(stream: &mut UnixStream) -> Result<(), Failure> {
    let mut greeting = Vec::with_capacity(40);
    push_u64(&mut greeting, WORKER_MAGIC_1);
    push_u64(&mut greeting, PROTOCOL_WIRE);
    // Two obsolete fields the daemon still reads after the version: CPU
    // affinity (1.14) and reserved space (1.11).
    push_u64(&mut greeting, 0);
    push_u64(&mut greeting, 0);
    stream.write_all(&greeting)?;
    stream.flush()?;

    if read_u64(stream)? != WORKER_MAGIC_2 {
        return Err(Failure::Protocol);
    }
    let version = read_u64(stream)?;
    if version >> 8 != 1 || version & 0xff < PROTOCOL_MINOR {
        return Err(Failure::Protocol);
    }
    // The daemon brackets its request loop with a first `stopWork`, so exactly
    // one `STDERR_LAST` arrives before it reads any request.
    finish(stream)
}

/// Read the daemon's stderr channel until the request finishes.
#[cfg(unix)]
fn finish(stream: &mut UnixStream) -> Result<(), Failure> {
    loop {
        match read_u64(stream)? {
            STDERR_NEXT => {
                let line = read_string(stream)?;
                debug!("nix: {}", String::from_utf8_lossy(&line));
            }
            STDERR_LAST => return Ok(()),
            STDERR_ERROR => {
                let message = read_string(stream)?;
                let _status = read_u64(stream)?;
                return Err(Failure::Rejected(
                    String::from_utf8_lossy(&message).into_owned(),
                ));
            }
            // Activity messages and the data tunnel only appear at protocol
            // 1.20 and later, so anything else means the peer ignored the
            // version we negotiated.
            _ => return Err(Failure::Protocol),
        }
    }
}

/// Seconds since the Unix epoch, the registration time the store records.
#[cfg(unix)]
fn registration_time() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |elapsed| elapsed.as_secs())
}

/// Append one protocol integer.
#[cfg(unix)]
fn push_u64(out: &mut Vec<u8>, value: u64) {
    out.extend_from_slice(&value.to_le_bytes());
}

/// The zero bytes that pad `len` to a multiple of eight.
#[cfg(unix)]
const fn padding(len: usize) -> usize {
    (8 - len % 8) % 8
}

/// Append one length-prefixed string with the protocol's eight-byte padding.
#[cfg(unix)]
fn push_string(out: &mut Vec<u8>, value: &[u8]) {
    push_u64(out, u64::try_from(value.len()).unwrap_or(u64::MAX));
    out.extend_from_slice(value);
    out.extend(std::iter::repeat_n(0_u8, padding(value.len())));
}

/// Read one protocol integer.
#[cfg(unix)]
fn read_u64(stream: &mut UnixStream) -> Result<u64, Failure> {
    let mut buffer = [0_u8; 8];
    stream.read_exact(&mut buffer)?;
    Ok(u64::from_le_bytes(buffer))
}

/// Read one length-prefixed string, discarding its padding.
#[cfg(unix)]
fn read_string(stream: &mut UnixStream) -> Result<Vec<u8>, Failure> {
    let len = read_u64(stream)?;
    if len > MAX_FIELD_LEN {
        return Err(Failure::Protocol);
    }
    let len = usize::try_from(len).map_err(|_| Failure::Protocol)?;
    let mut value = vec![0_u8; len];
    stream.read_exact(&mut value)?;
    let padding = padding(len);
    if padding > 0 {
        let mut discard = [0_u8; 8];
        stream.read_exact(&mut discard[..padding])?;
    }
    Ok(value)
}

/// Non-Unix platforms cannot publish a store entry with `rename` and bits.
#[cfg(not(unix))]
pub(super) fn add_file(
    store_path: &StorePath,
    _contents: &[u8],
    _content_address: Option<&str>,
) -> Result<(), WriteError> {
    Err(WriteError::Unsupported {
        path: store_path.to_string(),
    })
}

#[cfg(all(test, unix))]
mod tests {
    use std::{
        io::{Read as _, Write as _},
        os::unix::net::{UnixListener, UnixStream},
        path::PathBuf,
        sync::atomic::{AtomicUsize, Ordering},
        thread::JoinHandle,
    };

    use sha2::Digest as _;

    use super::{
        Archive, OP_ADD_TO_STORE_NAR, PROTOCOL_WIRE, STDERR_ERROR, STDERR_LAST, STDERR_NEXT,
        WORKER_MAGIC_1, WORKER_MAGIC_2, add_file, add_file_at, push_string, push_u64, read_string,
        read_u64,
    };
    use crate::{
        digest::{Digest, hex_digest},
        store::{EntryName, Store, StorePath, WriteError},
    };

    fn hex(bytes: &[u8]) -> String {
        use std::fmt::Write as _;
        bytes.iter().fold(String::new(), |mut out, byte| {
            write!(out, "{byte:02x}").expect("writing to a String never fails");
            out
        })
    }

    /// A listener on a scratch socket, and the thread that serves one
    /// connection and then removes the socket.
    fn fake_daemon(
        serve: impl FnOnce(&mut UnixStream) + Send + 'static,
    ) -> (PathBuf, JoinHandle<()>) {
        static NEXT: AtomicUsize = AtomicUsize::new(0);
        let dir = std::env::temp_dir().join(format!(
            "common-daemon-test-{}-{}",
            std::process::id(),
            NEXT.fetch_add(1, Ordering::Relaxed)
        ));
        std::fs::create_dir_all(&dir).expect("a scratch directory");
        let socket = dir.join("socket");
        let listener = UnixListener::bind(&socket).expect("a listening socket");
        let handle = std::thread::spawn(move || {
            let (mut stream, _) = listener.accept().expect("one connection");
            serve(&mut stream);
            std::fs::remove_dir_all(dir).ok();
        });
        (socket, handle)
    }

    fn entry_path(socket: &std::path::Path, name: &str) -> StorePath {
        let store = Store::at(socket.parent().unwrap()).expect("a scratch store");
        store.path(&Digest::from([0x42; 32]), &EntryName::new(name).unwrap())
    }

    /// Read the greeting and answer it with the version and the opening
    /// `STDERR_LAST`.
    fn greet(stream: &mut UnixStream) {
        assert_eq!(read_u64(stream).unwrap(), WORKER_MAGIC_1);
        assert_eq!(read_u64(stream).unwrap(), PROTOCOL_WIRE);
        assert_eq!(read_u64(stream).unwrap(), 0);
        assert_eq!(read_u64(stream).unwrap(), 0);
        let mut reply = Vec::new();
        push_u64(&mut reply, WORKER_MAGIC_2);
        push_u64(&mut reply, PROTOCOL_WIRE);
        push_u64(&mut reply, STDERR_LAST);
        stream.write_all(&reply).unwrap();
    }

    struct Request {
        path: String,
        content_address: String,
        nar: Vec<u8>,
    }

    /// Read one `AddToStoreNar` request and return its path, content address,
    /// and archive.
    fn read_request(stream: &mut UnixStream) -> Request {
        assert_eq!(read_u64(stream).unwrap(), OP_ADD_TO_STORE_NAR);
        let path = String::from_utf8(read_string(stream).unwrap()).unwrap();
        assert!(read_string(stream).unwrap().is_empty(), "no deriver");
        let hash = read_string(stream).unwrap();
        assert_eq!(read_u64(stream).unwrap(), 0, "no references");
        let _registered = read_u64(stream).unwrap();
        let size = read_u64(stream).unwrap();
        assert_eq!(read_u64(stream).unwrap(), 0, "not ultimate");
        assert_eq!(read_u64(stream).unwrap(), 0, "no signatures");
        let content_address = String::from_utf8(read_string(stream).unwrap()).unwrap();
        assert_eq!(read_u64(stream).unwrap(), 0, "no repair");
        assert_eq!(read_u64(stream).unwrap(), 1, "skip the signature check");

        let mut nar = vec![0_u8; usize::try_from(size).unwrap()];
        stream.read_exact(&mut nar).unwrap();
        let digest: [u8; 32] = sha2::Sha256::digest(&nar).into();
        assert_eq!(hash, hex_digest(&digest).into_bytes());
        Request {
            path,
            content_address,
            nar,
        }
    }

    #[test]
    fn a_write_reaches_the_daemon_and_is_acknowledged() {
        let contents = b"probe entry".to_vec();
        let expected = contents.clone();
        let (socket, daemon) = fake_daemon(move |stream| {
            greet(stream);
            let request = read_request(stream);
            assert!(request.content_address.is_empty(), "input-addressed");
            let archive = Archive::of(&expected);
            let mut assembled = archive.head.clone();
            assembled.extend_from_slice(archive.contents);
            assembled.extend_from_slice(&archive.tail);
            assert_eq!(request.nar, assembled, "the archive of one file");

            let mut reply = Vec::new();
            push_u64(&mut reply, STDERR_NEXT);
            push_string(&mut reply, b"copying path\n");
            push_u64(&mut reply, STDERR_LAST);
            stream.write_all(&reply).unwrap();
        });
        let path = entry_path(&socket, "probe-entry");
        add_file_at(&socket, &path, &contents, None).expect("the daemon acknowledged the write");
        daemon.join().expect("the stand-in daemon answered");
    }

    #[test]
    fn a_content_addressed_write_reaches_the_daemon() {
        // Contract value: Nix's content-address rendering over the flat hash of
        // "hello nix-cache" is this string (Nix 2.34.9). The daemon checks that
        // the path is the content address.
        let contents = b"hello nix-cache".to_vec();
        let expected = contents.clone();
        let expected_ca = "fixed:sha256:0s5dhskjzl2wc2q1cdr8k1nhs45ifnnjzdkxnz0idmk9rnpxszq8";
        let (socket, daemon) = fake_daemon(move |stream| {
            greet(stream);
            let request = read_request(stream);
            assert!(request.path.ends_with("-chart.png"), "{}", request.path);
            assert_eq!(request.content_address, expected_ca);
            let archive = Archive::of(&expected);
            let mut assembled = archive.head.clone();
            assembled.extend_from_slice(archive.contents);
            assembled.extend_from_slice(&archive.tail);
            assert_eq!(request.nar, assembled, "the archive of one file");

            let mut reply = Vec::new();
            push_u64(&mut reply, STDERR_LAST);
            stream.write_all(&reply).unwrap();
        });
        let store = Store::at(socket.parent().unwrap()).expect("a scratch store");
        let name = EntryName::new("chart.png").unwrap();
        let path = store.content_addressed_path(&name, &contents);
        let ca = super::super::content_address(&contents).to_string();
        assert_eq!(ca, expected_ca, "the derived content address is Nix's");
        add_file_at(&socket, &path, &contents, Some(&ca))
            .expect("the daemon acknowledged the write");
        daemon.join().expect("the stand-in daemon answered");
    }

    #[test]
    fn a_rejection_arrives_as_the_daemons_message() {
        let (socket, daemon) = fake_daemon(|stream| {
            greet(stream);
            read_request(stream);
            let mut reply = Vec::new();
            push_u64(&mut reply, STDERR_ERROR);
            push_string(&mut reply, b"cannot add path: it lacks a signature");
            push_u64(&mut reply, 1);
            stream.write_all(&reply).unwrap();
        });
        let path = entry_path(&socket, "rejected-entry");
        let error = add_file_at(&socket, &path, b"entry", None).unwrap_err();
        let WriteError::Rejected { message, .. } = error else {
            panic!("expected a rejection, got {error}");
        };
        assert!(message.contains("lacks a signature"), "{message}");
        daemon.join().unwrap();
    }

    #[test]
    fn an_older_daemon_is_a_protocol_error() {
        let (socket, daemon) = fake_daemon(|stream| {
            assert_eq!(read_u64(stream).unwrap(), WORKER_MAGIC_1);
            let mut reply = Vec::new();
            push_u64(&mut reply, WORKER_MAGIC_2);
            push_u64(&mut reply, PROTOCOL_WIRE - 1);
            stream.write_all(&reply).unwrap();
        });
        let path = entry_path(&socket, "old-daemon-entry");
        let error = add_file_at(&socket, &path, b"entry", None).unwrap_err();
        assert!(matches!(error, WriteError::Protocol), "{error}");
        daemon.join().unwrap();
    }

    #[test]
    fn a_stranger_on_the_socket_is_a_protocol_error() {
        let (socket, daemon) = fake_daemon(|stream| {
            assert_eq!(read_u64(stream).unwrap(), WORKER_MAGIC_1);
            let mut reply = Vec::new();
            push_u64(&mut reply, WORKER_MAGIC_1);
            stream.write_all(&reply).unwrap();
        });
        let path = entry_path(&socket, "stranger-entry");
        let error = add_file_at(&socket, &path, b"entry", None).unwrap_err();
        assert!(matches!(error, WriteError::Protocol), "{error}");
        daemon.join().unwrap();
    }

    #[test]
    fn a_missing_socket_is_a_connection_failure() {
        let dir = std::env::temp_dir().join(format!("common-daemon-gone-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let socket = dir.join("socket");
        let path = entry_path(&socket, "missing-entry");
        let error = add_file_at(&socket, &path, b"entry", None).unwrap_err();
        assert!(matches!(error, WriteError::Connect { .. }), "{error}");
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn the_archive_matches_a_nix_store_dump() {
        // Contract value: `nix-store --dump` of a file containing
        // "hello nix-cache". The daemon restores this archive and compares its
        // hash and size with what the request announces.
        let archive = Archive::of(b"hello nix-cache");
        let mut nar = archive.head.clone();
        nar.extend_from_slice(archive.contents);
        nar.extend_from_slice(&archive.tail);
        assert_eq!(
            hex(&nar),
            concat!(
                "0d000000000000006e69782d617263686976652d310000000100000000000000",
                "2800000000000000040000000000000074797065000000000700000000000000",
                "726567756c6172000800000000000000636f6e74656e74730f00000000000000",
                "68656c6c6f206e69782d63616368650001000000000000002900000000000000",
            )
        );
        assert_eq!(archive.len(), 128);
    }

    #[test]
    fn request_fields_are_in_wire_order() {
        let path = "/nix/store/abc-common-ohlcv-1m";
        let archive = Archive::of(b"nar");
        let mut request = Vec::new();
        archive.write_request(&mut request, path, 7, None);

        let mut expected = Vec::new();
        expected.extend_from_slice(&OP_ADD_TO_STORE_NAR.to_le_bytes());
        push_string(&mut expected, path.as_bytes());
        push_string(&mut expected, b"");
        push_string(&mut expected, archive.hash().as_bytes());
        for value in [0, 7, archive.len(), 0, 0] {
            expected.extend_from_slice(&value.to_le_bytes());
        }
        push_string(&mut expected, b"");
        expected.extend_from_slice(&0_u64.to_le_bytes());
        expected.extend_from_slice(&1_u64.to_le_bytes());
        expected.extend_from_slice(&archive.head);
        expected.extend_from_slice(archive.contents);
        expected.extend_from_slice(&archive.tail);
        assert_eq!(request, expected);
    }

    /// A real round trip, off by default: it writes into the machine's store.
    #[test]
    fn a_live_write_registers_the_path() {
        if std::env::var_os("COMMON_NIX_STORE_LIVE_TEST").is_none() {
            eprintln!("skipping: set COMMON_NIX_STORE_LIVE_TEST to write through the daemon");
            return;
        }
        let root = std::path::Path::new(super::super::DEFAULT_STORE_DIR);
        if crate::store::store_dir() != root {
            eprintln!(
                "skipping: NIX_STORE_DIR points away from {}",
                root.display()
            );
            return;
        }
        let store = Store::at(root).expect("the default store root");
        let digest: [u8; 32] = sha2::Sha256::digest(std::process::id().to_le_bytes()).into();
        let path = store.path(
            &Digest::from(digest),
            &EntryName::new("common-write-probe").expect("a valid name"),
        );
        add_file(&path, b"common probe", None).expect("the daemon accepts a trusted write");
        assert!(path.as_path().is_file(), "the entry is readable at {path}");
        add_file(&path, b"common probe", None).expect("duplicate is fine");

        let name = EntryName::new("common-ca-probe").expect("a valid name");
        let bytes = format!("common content-addressed probe {}", std::process::id());
        let daemon_store = Store::nix().expect("the default Nix store");
        let ca_path = daemon_store
            .write_content_addressed(&name, bytes.as_bytes())
            .expect("the daemon accepts a content-addressed write");
        assert_eq!(
            daemon_store.read(&ca_path).unwrap().as_deref(),
            Some(bytes.as_bytes()),
            "the entry is readable at {ca_path}"
        );
        assert_eq!(
            daemon_store
                .write_content_addressed(&name, bytes.as_bytes())
                .expect("duplicate is fine"),
            ca_path,
            "duplicate is the same path"
        );
    }
}
