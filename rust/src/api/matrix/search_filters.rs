use matrix_sdk::ruma::{
    events::room::message::{MessageType, Relation, RoomMessageEventContent},
    html::{Html, NodeData, NodeRef},
    UserId,
};

use super::search_query::escape_tantivy_phrase;
use super::{api_err, message_search_index_query, MessageSearchFilters, MessageSearchKind};

impl MessageSearchFilters {
    pub(super) fn validate(&self) -> Result<(), String> {
        if self
            .sender_id
            .as_ref()
            .is_some_and(|sender| UserId::parse(sender).is_err())
        {
            return Err(api_err("search", "Invalid sender Matrix ID".to_owned()));
        }
        if self.start_timestamp_ms.is_some_and(|start| start < 0)
            || self.end_timestamp_ms.is_some_and(|end| end < 0)
            || matches!((self.start_timestamp_ms, self.end_timestamp_ms), (Some(start), Some(end)) if start >= end)
        {
            return Err(api_err("search", "Invalid search date range".to_owned()));
        }
        Ok(())
    }

    pub(super) fn is_active(&self) -> bool {
        self.sender_id.is_some()
            || self.start_timestamp_ms.is_some()
            || self.end_timestamp_ms.is_some()
            || self.kind.is_some()
    }

    pub(super) fn index_query(&self, terms: &[String]) -> String {
        let text = message_search_index_query(terms);
        let text = if text.is_empty() { "*" } else { &text };
        let start = self.start_timestamp_ms.unwrap_or(0);
        let range = match self.end_timestamp_ms {
            Some(end) => format!("[{start} TO {end}}}"),
            None => format!("[{start} TO *]"),
        };
        let mut query = format!("({text}) AND original_timestamp_ms:{range}");
        if let Some(sender) = &self.sender_id {
            query.push_str(&format!(
                " AND sender:\"{}\"",
                escape_tantivy_phrase(sender)
            ));
        }
        query
    }

    pub(super) fn matches_timestamp(&self, timestamp: u64) -> bool {
        self.start_timestamp_ms
            .is_none_or(|start| timestamp >= start as u64)
            && self
                .end_timestamp_ms
                .is_none_or(|end| timestamp < end as u64)
    }

    pub(super) fn matches_content(&self, content: &RoomMessageEventContent) -> bool {
        let Some(kind) = self.kind else { return true };
        let msgtype = match &content.relates_to {
            Some(Relation::Replacement(replacement)) => &replacement.new_content.msgtype,
            _ => &content.msgtype,
        };
        match kind {
            MessageSearchKind::Image => matches!(msgtype, MessageType::Image(_)),
            MessageSearchKind::Video => matches!(msgtype, MessageType::Video(_)),
            MessageSearchKind::Audio => matches!(msgtype, MessageType::Audio(_)),
            MessageSearchKind::File => matches!(msgtype, MessageType::File(_)),
            MessageSearchKind::Link => !web_links(msgtype).is_empty(),
        }
    }
}

pub(super) fn web_links(msgtype: &MessageType) -> Vec<String> {
    let (body, formatted) = match msgtype {
        MessageType::Text(text) => (&text.body, text.formatted.as_ref()),
        MessageType::Notice(text) => (&text.body, text.formatted.as_ref()),
        MessageType::Emote(text) => (&text.body, text.formatted.as_ref()),
        _ => return Vec::new(),
    };
    let body = super::strip_reply_fallback(body);
    let mut links: Vec<String> = body
        .split(|character: char| {
            character.is_whitespace()
                || matches!(
                    character,
                    '<' | '>'
                        | '"'
                        | '\''
                        | '('
                        | ')'
                        | '['
                        | ']'
                        | '：'
                        | '，'
                        | '。'
                        | '（'
                        | '）'
                        | '【'
                        | '】'
                        | '！'
                        | '？'
                )
        })
        .map(|value| value.trim_end_matches(['.', ',', ';', '!', '?']))
        .filter(|value| is_web_url(value))
        .map(str::to_owned)
        .collect();
    if let Some(html) = super::message_content::sanitized_reply_formatted_body(formatted) {
        for node in Html::parse(&html).children() {
            collect_web_links(node, &mut links);
        }
    }
    let mut seen = std::collections::HashSet::new();
    links.retain(|link| seen.insert(link.clone()));
    links
}

fn is_web_url(value: &str) -> bool {
    url::Url::parse(value)
        .is_ok_and(|url| matches!(url.scheme(), "http" | "https") && url.host_str().is_some())
}

fn collect_web_links(node: NodeRef, links: &mut Vec<String>) {
    if let NodeData::Element(element) = node.data() {
        if element.name.local.as_ref() == "a" {
            for attr in element.attrs.borrow().iter() {
                if attr.name.local.as_ref() == "href" && is_web_url(&attr.value) {
                    links.push(attr.value.to_string());
                }
            }
        }
    }
    for child in node.children() {
        collect_web_links(child, links);
    }
}
