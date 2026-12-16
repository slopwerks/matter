use matrix_sdk::ruma::events::room::{message::RoomMessageEventContent, MediaSource};

use super::*;

pub(super) fn media(
    content: &RoomMessageEventContent,
    event: &serde_json::Value,
    result: &MessageSearchResult,
    is_me: bool,
) -> (Option<ChatMessage>, Option<String>, Option<i32>) {
    use matrix_sdk::ruma::events::room::message::MessageType as RumaType;
    let (
        kind,
        source,
        filename,
        caption,
        size,
        mime,
        width,
        height,
        duration,
        thumbnail,
        thumbnail_size,
    ) = match &content.msgtype {
        RumaType::Image(image) => {
            let info = image.info.as_deref();
            (
                MessageType::Image,
                &image.source,
                image.filename(),
                image.caption(),
                info.and_then(|info| uint_to_i32(info.size)),
                info.and_then(|info| info.mimetype.clone()),
                info.and_then(|info| uint_to_i32(info.width)),
                info.and_then(|info| uint_to_i32(info.height)),
                None,
                info.and_then(|info| info.thumbnail_source.as_ref()),
                info.and_then(|info| info.thumbnail_info.as_deref())
                    .and_then(|info| uint_to_i32(info.size)),
            )
        }
        RumaType::Video(video) => {
            let info = video.info.as_deref();
            (
                MessageType::Video,
                &video.source,
                video.filename(),
                video.caption(),
                info.and_then(|info| uint_to_i32(info.size)),
                info.and_then(|info| info.mimetype.clone()),
                info.and_then(|info| uint_to_i32(info.width)),
                info.and_then(|info| uint_to_i32(info.height)),
                info.and_then(|info| info.duration)
                    .and_then(|duration| duration.as_millis().try_into().ok()),
                info.and_then(|info| info.thumbnail_source.as_ref()),
                info.and_then(|info| info.thumbnail_info.as_deref())
                    .and_then(|info| uint_to_i32(info.size)),
            )
        }
        RumaType::Audio(audio) => {
            let info = audio.info.as_deref();
            (
                MessageType::File,
                &audio.source,
                audio.filename(),
                audio.caption(),
                info.and_then(|info| uint_to_i32(info.size)),
                info.and_then(|info| info.mimetype.clone())
                    .or_else(|| Some("audio/*".to_owned())),
                None,
                None,
                info.and_then(|info| info.duration)
                    .and_then(|duration| duration.as_millis().try_into().ok()),
                None,
                None,
            )
        }
        RumaType::File(file) => {
            let info = file.info.as_deref();
            (
                MessageType::File,
                &file.source,
                file.filename(),
                file.caption(),
                info.and_then(|info| uint_to_i32(info.size)),
                info.and_then(|info| info.mimetype.clone()),
                None,
                None,
                None,
                None,
                None,
            )
        }
        _ => return (None, None, None),
    };
    let mut message = sdk_timeline::base_message(
        &result.event_id,
        &result.sender_id,
        &result.sender_name,
        &result.timestamp,
        is_me,
        filename.to_owned(),
        None,
        Vec::new(),
        false,
        kind,
        None,
    );
    message.image_url = match source {
        MediaSource::Plain(url) => Some(url.to_string()),
        _ => None,
    };
    message.media_source_json = serde_json::to_string(source).ok();
    message.filename = Some(filename.to_owned());
    message.caption = caption.map(str::to_owned);
    message.file_size = size;
    message.mime_type = mime;
    message.image_width = width;
    message.image_height = height;
    message.duration_ms = duration;
    message.is_edited = result.is_edited;
    message.image_metadata = super::image_caption::metadata(event);
    (
        Some(message),
        thumbnail.and_then(|source| serde_json::to_string(source).ok()),
        thumbnail_size,
    )
}
