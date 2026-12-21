use super::*;

#[cfg(target_os = "linux")]
use crate::platform::linux::virtual_display::{owned_by, toggle};
#[cfg(target_os = "linux")]
pub(super) use crate::platform::linux::virtual_display::{release, supported};
#[cfg(windows)]
pub(super) use crate::virtual_display_manager::{
    release_session_display as release, session_display_supported as supported,
};
#[cfg(windows)]
use crate::virtual_display_manager::{
    session_display_owned_by as owned_by, toggle_session_display as toggle,
};

fn connected(id: i32) -> bool {
    AUTHED_CONNS
        .lock()
        .unwrap()
        .iter()
        .any(|c| c.conn_id == id && c.conn_type == AuthConnType::Remote)
}

impl Connection<'_> {
    pub(super) async fn toggle_session_display(&mut self, on: bool) {
        if !self.is_authed_remote_conn() {
            return;
        }
        let id = self.inner.id;
        let allowed = self.peer_keyboard_enabled();
        let request = tokio::task::spawn_blocking(move || {
            if !connected(id) {
                return (false, None);
            }
            let result = if !allowed || (on && privacy_mode::is_in_privacy_mode()) {
                Err(hbb_common::anyhow::anyhow!(
                    "Control permission is required and privacy mode must be off."
                ))
            } else {
                toggle(id, on)
            };
            // Dropping the connection does not cancel an already queued blocking job.
            if !connected(id) {
                release(id);
                return (false, None);
            }
            (owned_by(id), result.err().map(|e| e.to_string()))
        })
        .await;
        let (active, error) = match request {
            Ok(outcome) => outcome,
            Err(e) => (false, Some(e.to_string())),
        };

        // Only the requesting session receives the ownership acknowledgement.
        let mut misc = Misc::new();
        misc.set_toggle_virtual_display(ToggleVirtualDisplay {
            display: crate::common::SESSION_DISPLAY,
            on: active,
            ..Default::default()
        });
        let mut reply = Message::new();
        reply.set_misc(misc);
        self.send(reply).await;
        if let Some(text) = error {
            let mut reply = Message::new();
            reply.set_message_box(MessageBox {
                msgtype: "nook-nocancel-hasclose".into(),
                title: "Virtual display".into(),
                text,
                ..Default::default()
            });
            self.send(reply).await;
        }
    }
}
