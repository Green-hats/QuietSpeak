use serde_json::{json, Value};
use std::collections::HashMap;
use tsclientlib::{events::Event, ClientId, MessageHandle, MessageTarget};

pub(crate) struct PendingChat {
    pub text: String,
    pub channel: u64,
    pub nickname: String,
    pub own: u16,
    pub scope: &'static str,
    pub target_client: Option<u16>,
    pub target_name: Option<String>,
}

#[derive(Default)]
pub(crate) struct ChatDelivery {
    pending: HashMap<MessageHandle, PendingChat>,
}

impl ChatDelivery {
    pub fn track(&mut self, handle: MessageHandle, chat: PendingChat) {
        self.pending.insert(handle, chat);
    }

    pub fn clear(&mut self) {
        self.pending.clear();
    }

    pub fn complete(&mut self, handle: MessageHandle, succeeded: bool) -> Option<Value> {
        let chat = self.pending.remove(&handle)?;
        succeeded.then(|| {
            json!({
                "type": "chat",
                "sender": chat.nickname,
                "client": chat.target_client.unwrap_or(chat.own),
                "recipient": chat.target_name,
                "text": chat.text,
                "channel": chat.channel,
                "scope": chat.scope,
                "outgoing": true
            })
        })
    }
}

pub(crate) fn notification(event: Event, own: Option<ClientId>, channel: u64) -> Option<Value> {
    let Event::Message {
        target,
        invoker,
        message,
    } = event
    else {
        return None;
    };
    let outgoing = own == Some(invoker.id);
    if matches!(target, MessageTarget::Poke(_)) {
        if outgoing {
            return None;
        }
        return Some(json!({
            "type": "poke",
            "sender": invoker.name,
            "client": invoker.id.0,
            "text": message
        }));
    }
    // Our channel & private sends are displayed by their successful command result.
    // TS3 can also echo them before or after that result. Ignore only our own echo;
    // distinct sends retain their individual handles, even with identical text.
    if outgoing && matches!(target, MessageTarget::Channel | MessageTarget::Client(_)) {
        return None;
    }
    let scope = match target {
        MessageTarget::Channel => "channel",
        MessageTarget::Server => "server",
        _ => "private",
    };
    Some(json!({
        "type": "chat",
        "sender": invoker.name,
        "client": invoker.id.0,
        "text": message,
        "channel": channel,
        "scope": scope,
        "outgoing": outgoing
    }))
}

#[cfg(test)]
mod tests {
    use super::*;
    use tsclientlib::Invoker;

    const OWN: ClientId = ClientId(7);
    const CHANNEL: u64 = 42;

    fn pending() -> PendingChat {
        PendingChat {
            text: "同一句话".into(),
            channel: CHANNEL,
            nickname: "测试用户".into(),
            own: OWN.0,
            scope: "channel",
            target_client: None,
            target_name: None,
        }
    }

    fn incoming(sender: ClientId, target: MessageTarget) -> Event {
        Event::Message {
            target,
            invoker: Invoker {
                name: "测试用户".into(),
                id: sender,
                uid: None,
            },
            message: "同一句话".into(),
        }
    }

    #[test]
    fn own_channel_message_appears_once_in_either_echo_ack_order() {
        for echo_first in [true, false] {
            let mut delivery = ChatDelivery::default();
            delivery.track(MessageHandle(1), pending());
            let mut displayed = Vec::new();
            if echo_first {
                displayed.extend(notification(
                    incoming(OWN, MessageTarget::Channel),
                    Some(OWN),
                    CHANNEL,
                ));
            }
            displayed.extend(delivery.complete(MessageHandle(1), true));
            if !echo_first {
                displayed.extend(notification(
                    incoming(OWN, MessageTarget::Channel),
                    Some(OWN),
                    CHANNEL,
                ));
            }
            assert_eq!(displayed.len(), 1, "echo_first={echo_first}");
            assert_eq!(displayed[0]["text"], "同一句话");
            assert_eq!(displayed[0]["channel"], CHANNEL);
            assert_eq!(displayed[0]["outgoing"], true);
        }
    }

    #[test]
    fn two_identical_sends_remain_two_messages_with_interleaved_echoes() {
        let mut delivery = ChatDelivery::default();
        delivery.track(MessageHandle(1), pending());
        delivery.track(MessageHandle(2), pending());
        let mut displayed = Vec::new();
        displayed.extend(notification(
            incoming(OWN, MessageTarget::Channel),
            Some(OWN),
            CHANNEL,
        ));
        displayed.extend(delivery.complete(MessageHandle(2), true));
        displayed.extend(notification(
            incoming(OWN, MessageTarget::Channel),
            Some(OWN),
            CHANNEL,
        ));
        displayed.extend(delivery.complete(MessageHandle(1), true));
        assert_eq!(displayed.len(), 2);
        assert!(displayed
            .iter()
            .all(|message| message["text"] == "同一句话"));
    }

    #[test]
    fn successful_send_without_echo_keeps_original_channel() {
        let mut delivery = ChatDelivery::default();
        delivery.track(MessageHandle(1), pending());
        let message = delivery.complete(MessageHandle(1), true).unwrap();
        assert_eq!(message["channel"], CHANNEL);
        assert!(delivery.complete(MessageHandle(1), true).is_none());
    }

    #[test]
    fn rejected_and_abandoned_sends_do_not_display() {
        let mut delivery = ChatDelivery::default();
        delivery.track(MessageHandle(1), pending());
        assert!(delivery.complete(MessageHandle(1), false).is_none());
        assert!(delivery.complete(MessageHandle(1), true).is_none());
        delivery.track(MessageHandle(2), pending());
        delivery.clear();
        assert!(delivery.complete(MessageHandle(2), true).is_none());
    }

    #[test]
    fn other_participant_with_same_name_and_text_is_not_suppressed() {
        let message = notification(
            incoming(ClientId(8), MessageTarget::Channel),
            Some(OWN),
            CHANNEL,
        )
        .unwrap();
        assert_eq!(message["text"], "同一句话");
        assert_eq!(message["outgoing"], false);
        assert_eq!(message["client"], 8);
    }

    #[test]
    fn server_private_and_poke_messages_keep_their_scope() {
        let server =
            notification(incoming(OWN, MessageTarget::Server), Some(OWN), CHANNEL).unwrap();
        assert_eq!(server["scope"], "server");
        assert_eq!(server["outgoing"], true);

        // Outgoing private echo is suppressed because ChatDelivery emits it with recipient.
        assert!(notification(
            incoming(OWN, MessageTarget::Client(ClientId(8))),
            Some(OWN),
            CHANNEL
        )
        .is_none());

        let incoming_dm = notification(
            incoming(ClientId(8), MessageTarget::Client(OWN)),
            Some(OWN),
            CHANNEL,
        )
        .unwrap();
        assert_eq!(incoming_dm["scope"], "private");
        assert_eq!(incoming_dm["outgoing"], false);
        assert_eq!(incoming_dm["client"], 8);

        let mut delivery = ChatDelivery::default();
        delivery.track(
            MessageHandle(9),
            PendingChat {
                text: "私聊内容".into(),
                channel: CHANNEL,
                nickname: "你".into(),
                own: OWN.0,
                scope: "private",
                target_client: Some(8),
                target_name: Some("Alice".into()),
            },
        );
        let outgoing_dm = delivery.complete(MessageHandle(9), true).unwrap();
        assert_eq!(outgoing_dm["scope"], "private");
        assert_eq!(outgoing_dm["recipient"], "Alice");
        assert_eq!(outgoing_dm["client"], 8);

        let poke = notification(
            incoming(ClientId(8), MessageTarget::Poke(OWN)),
            Some(OWN),
            CHANNEL,
        )
        .unwrap();
        assert_eq!(poke["type"], "poke");
        assert_eq!(poke["client"], 8);
        assert_eq!(poke["text"], "同一句话");
    }
}
