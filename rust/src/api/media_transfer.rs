//! Cancellable, file-backed playback transfers. No attachment bytes cross FFI.
use std::{
    io::{BufReader, Read, Write},
    path::Path,
    time::{Duration, Instant},
};

use flutter_rust_bridge::frb;
use futures_util::StreamExt;
use matrix_sdk::ruma::events::room::MediaSource;
use tempfile::NamedTempFile;
use tokio::{io::AsyncWriteExt, sync::watch};

use super::matrix::{
    get_client, media_client_identity, media_download_url, reacquire_media_client,
};

const TRANSFER_TIMEOUT: Duration = Duration::from_secs(30 * 60);
const COPY_BUFFER_SIZE: usize = 64 * 1024;
const PROGRESS_EMIT_INTERVAL: Duration = Duration::from_millis(150);

#[frb]
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum MediaTransferPhase {
    Downloading,
    Decrypting,
}

#[frb]
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct MediaTransferProgress {
    pub phase: MediaTransferPhase,
    pub received_bytes: u64,
    pub total_bytes: Option<u64>,
}

struct ProgressReporter<'a> {
    sink: Option<&'a crate::frb_generated::StreamSink<MediaTransferProgress>>,
    last_emit: Option<Instant>,
}

impl<'a> ProgressReporter<'a> {
    fn new(sink: Option<&'a crate::frb_generated::StreamSink<MediaTransferProgress>>) -> Self {
        Self {
            sink,
            last_emit: None,
        }
    }

    fn emit(
        &mut self,
        phase: MediaTransferPhase,
        received_bytes: u64,
        total_bytes: Option<u64>,
        force: bool,
    ) {
        let Some(sink) = self.sink else {
            return;
        };
        let now = Instant::now();
        if !force
            && self
                .last_emit
                .is_some_and(|last| now.duration_since(last) < PROGRESS_EMIT_INTERVAL)
        {
            return;
        }
        self.last_emit = Some(now);
        let _ = sink.add(MediaTransferProgress {
            phase,
            received_bytes,
            total_bytes,
        });
    }
}

fn parse_media_source(media_source_json: &str) -> Result<MediaSource, String> {
    if media_source_json.starts_with("mxc://") {
        return Ok(MediaSource::Plain(matrix_sdk::ruma::OwnedMxcUri::from(
            media_source_json,
        )));
    }
    serde_json::from_str(media_source_json).map_err(|e| format!("Invalid media source: {e}"))
}

/// A cancellation handle, created before starting an asynchronous
/// transfer so disposal can cancel even before Rust begins the download.
#[frb(opaque)]
pub struct MediaTransfer {
    cancelled: watch::Sender<bool>,
}

impl MediaTransfer {
    #[frb(sync)]
    pub fn new() -> Self {
        Self {
            cancelled: watch::channel(false).0,
        }
    }

    #[frb(sync)]
    pub fn cancel(&self) {
        self.cancelled.send_replace(true);
    }

    pub(crate) fn cancellation(&self) -> watch::Receiver<bool> {
        self.cancelled.subscribe()
    }

    pub(crate) fn is_cancelled(&self) -> bool {
        *self.cancelled.borrow()
    }
}

impl Default for MediaTransfer {
    fn default() -> Self {
        Self::new()
    }
}

fn check_cancelled(cancelled: &watch::Sender<bool>, deadline: Instant) -> Result<(), String> {
    if *cancelled.borrow() {
        return Err("Media transfer cancelled.".to_string());
    }
    if Instant::now() >= deadline {
        return Err("Media transfer timed out. Please retry.".to_string());
    }
    Ok(())
}

/// The SDK checks metadata, AES-CTR and the ciphertext SHA-256, including the
/// final EOF read. The output stays private and unnamed until all checks pass.
fn decrypt_file(
    encrypted: NamedTempFile,
    source: MediaSource,
    cancelled: watch::Sender<bool>,
    deadline: Instant,
) -> Result<NamedTempFile, String> {
    let mut reader =
        BufReader::with_capacity(COPY_BUFFER_SIZE, encrypted.reopen().map_err(io_error)?);
    let MediaSource::Encrypted(file) = source else {
        return Err("Expected encrypted media.".to_string());
    };
    let mut decryptor =
        matrix_sdk_base::crypto::AttachmentDecryptor::new(&mut reader, (*file).into())
            .map_err(|e| format!("Invalid encrypted media: {e}"))?;
    let mut output = NamedTempFile::new_in(encrypted.path().parent().unwrap()).map_err(io_error)?;
    let mut buffer = [0u8; COPY_BUFFER_SIZE];
    loop {
        check_cancelled(&cancelled, deadline)?;
        let length = decryptor
            .read(&mut buffer)
            .map_err(|e| format!("Media decryption failed: {e}"))?;
        if length == 0 {
            break;
        }
        output.write_all(&buffer[..length]).map_err(io_error)?;
    }
    output.flush().map_err(io_error)?;
    check_cancelled(&cancelled, deadline)?;
    Ok(output)
}

fn io_error(error: std::io::Error) -> String {
    format!("Media file operation failed: {error}")
}

/// Download to a private temporary file using the active account's SDK HTTP
/// client. The expected user and session instance must still match at publish.
/// `destination` is in a fresh application-owned directory, never a user path.
#[frb]
pub async fn download_media_source_to_file(
    transfer: &MediaTransfer,
    media_source_json: String,
    expected_user_id: String,
    destination: String,
) -> Result<(), String> {
    download_media_source_to_file_impl(
        transfer,
        media_source_json,
        expected_user_id,
        destination,
        None,
        false,
    )
    .await
}

/// Download either a plain or encrypted Matrix media source to a private
/// temporary file while streaming throttled progress updates.
#[frb]
pub async fn download_media_source_to_file_with_progress(
    transfer: &MediaTransfer,
    media_source_json: String,
    expected_user_id: String,
    destination: String,
    sink: crate::frb_generated::StreamSink<MediaTransferProgress>,
) -> Result<(), String> {
    download_media_source_to_file_impl(
        transfer,
        media_source_json,
        expected_user_id,
        destination,
        Some(&sink),
        true,
    )
    .await
}

/// Download and decrypt small media previews in bounded memory. Unlike the
/// file transfer above, this path keeps bytes on the Dart side and is used by
/// cancellable thumbnail lanes.
#[frb]
pub async fn download_media_source_bytes_cancellable(
    transfer: &MediaTransfer,
    media_source_json: String,
    max_size_bytes: i32,
    expected_user_id: Option<String>,
) -> Result<Vec<u8>, String> {
    if transfer.is_cancelled() {
        return Err("Media transfer cancelled.".to_string());
    }
    super::matrix::media_download::download_media_source_bytes_cancellable(
        media_source_json,
        max_size_bytes,
        expected_user_id,
        transfer,
    )
    .await
}

async fn download_media_source_to_file_impl(
    transfer: &MediaTransfer,
    media_source_json: String,
    expected_user_id: String,
    destination: String,
    progress_sink: Option<&crate::frb_generated::StreamSink<MediaTransferProgress>>,
    allow_plain: bool,
) -> Result<(), String> {
    let deadline = Instant::now() + TRANSFER_TIMEOUT;
    check_cancelled(&transfer.cancelled, deadline)?;
    let source = parse_media_source(&media_source_json)?;
    if !allow_plain && !matches!(source, MediaSource::Encrypted(_)) {
        return Err("Expected encrypted media.".to_string());
    }
    let client = get_client().await.ok_or("No active account.")?;
    if client.user_id().map(|id| id.as_str()) != Some(expected_user_id.as_str()) {
        return Err("Media account changed.".to_string());
    }
    let identity = media_client_identity(&client).await?;
    let url = media_download_url(&client, &source)?;
    let session = client
        .matrix_auth()
        .session()
        .ok_or("No authenticated session.")?;
    let http_client = client.http_client().clone();
    drop(client); // Never keep a lifecycle lease across network I/O.
    let parent = Path::new(&destination)
        .parent()
        .ok_or("Missing media directory.")?;
    let staged = NamedTempFile::new_in(parent).map_err(io_error)?;
    let mut cancelled = transfer.cancelled.subscribe();
    let mut account_check = tokio::time::interval(Duration::from_millis(250));
    let mut reporter = ProgressReporter::new(progress_sink);
    let received = {
        let download = async {
            let response = http_client
                .get(url)
                // Android's shared client otherwise caps the full body at 30s.
                .timeout(TRANSFER_TIMEOUT)
                .bearer_auth(session.tokens.access_token)
                .send()
                .await
                .map_err(|e| format!("Media download failed: {e}"))?;
            // Refuse partial and empty-success responses as well as HTTP errors.
            if response.status().as_u16() != 200 {
                return Err(format!(
                    "Media download failed (HTTP {}).",
                    response.status()
                ));
            }
            let expected_length = response.content_length();
            reporter.emit(MediaTransferPhase::Downloading, 0, expected_length, true);
            let mut received = 0u64;
            let mut output = tokio::fs::File::from_std(staged.reopen().map_err(io_error)?);
            let mut stream = response.bytes_stream();
            while let Some(chunk) = stream.next().await {
                check_cancelled(&transfer.cancelled, deadline)?;
                let chunk = chunk.map_err(|e| format!("Media download failed: {e}"))?;
                received = received
                    .checked_add(chunk.len() as u64)
                    .ok_or("Media is too large.")?;
                output.write_all(&chunk).await.map_err(io_error)?;
                reporter.emit(
                    MediaTransferPhase::Downloading,
                    received,
                    expected_length,
                    false,
                );
            }
            output.flush().await.map_err(io_error)?;
            if expected_length.is_some_and(|expected| expected != received) {
                return Err("Incomplete media download.".to_string());
            }
            reporter.emit(
                MediaTransferPhase::Downloading,
                received,
                expected_length.or(Some(received)),
                true,
            );
            Ok::<_, String>(received)
        };
        tokio::pin!(download);
        loop {
            tokio::select! {
                biased;
                _ = async {
                    // Drop watch::Ref before select runs another async branch.
                    let _ = cancelled.wait_for(|value| *value).await;
                } => return Err("Media transfer cancelled.".to_string()),
                _ = tokio::time::sleep_until(tokio::time::Instant::from_std(deadline)) => {
                    return Err("Media transfer timed out. Please retry.".to_string());
                }
                _ = account_check.tick() => { reacquire_media_client(&identity).await?; }
                result = &mut download => { break result?; }
            }
        }
    };
    reacquire_media_client(&identity).await?;
    let output = match source {
        MediaSource::Encrypted(_) => {
            reporter.emit(
                MediaTransferPhase::Decrypting,
                received,
                Some(received),
                true,
            );
            let cancellation = transfer.cancelled.clone();
            tokio::task::spawn_blocking(move || {
                decrypt_file(staged, source, cancellation, deadline)
            })
            .await
            .map_err(|e| format!("Media decryption worker failed: {e}"))??
        }
        MediaSource::Plain(_) => staged,
    };
    // Hold this lease only for the final publication, preventing account removal
    // between the identity check and returning the verified file to Flutter.
    let _client = reacquire_media_client(&identity).await?;
    check_cancelled(&transfer.cancelled, deadline)?;
    output
        .persist_noclobber(&destination)
        .map_err(|e| format!("Cannot publish media: {e}"))?;
    Ok(())
}

#[cfg(test)]
#[path = "../media_transfer_tests.rs"]
mod tests;
