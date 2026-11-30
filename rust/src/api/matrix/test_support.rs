//! Shared isolation for tests that replace the process-wide account state.

use super::*;

pub(crate) static ACCOUNT_TEST_LOCK: Lazy<Mutex<()>> = Lazy::new(|| Mutex::new(()));

/// Capture only while holding `ACCOUNT_TEST_LOCK`, before changing account state.
/// Declare this guard after the lock guard so restoration finishes before unlock.
pub(crate) struct AccountTestState {
    active: Option<String>,
    clients: HashMap<String, ClientEntry>,
    notification_settings: HashMap<String, matrix_sdk::notification_settings::NotificationSettings>,
    pending: Option<PendingEntry>,
    relogin: Option<SessionRelogin>,
    connection: ConnectionStatus,
    expiry: Option<SessionExpiry>,
    sync_generation: u64,
    subscription_user: Option<String>,
    subscriptions: RoomSubscriptionState,
    verification: Option<VerificationSession>,
    sync_task: Option<SyncTask>,
    typing_task: Option<TypingTask>,
}

impl AccountTestState {
    pub(crate) async fn capture() -> Self {
        let _pending_lifecycle = PENDING_LIFECYCLE.lock().await;
        let _lifecycle = SYNC_LIFECYCLE.write().await;
        let expiry = *SESSION_EXPIRY.read().unwrap_or_else(|e| e.into_inner());
        let state = Self {
            active: ACTIVE_USER.write().await.take(),
            clients: std::mem::take(&mut *CLIENTS.write().await),
            notification_settings: std::mem::take(&mut *NOTIFICATION_SETTINGS.write().await),
            pending: PENDING.write().await.take(),
            relogin: SESSION_RELOGIN.write().await.take(),
            connection: get_connection_status(),
            expiry,
            sync_generation: SYNC_GENERATION.load(Ordering::SeqCst),
            subscription_user: SUBSCRIPTION_USER.write().await.take(),
            subscriptions: std::mem::replace(
                &mut *ROOM_SUBSCRIPTION.lock().await,
                RoomSubscriptionState {
                    desired: HashMap::new(),
                    active: None,
                    active_generation: None,
                },
            ),
            verification: VERIFICATION_SESSION.write().await.take(),
            sync_task: SYNC_TASK.lock().await.take(),
            typing_task: TYPING_TASK.lock().await.take(),
        };
        reset_connection_status();
        state
    }

    async fn restore(&mut self) {
        let _pending_lifecycle = PENDING_LIFECYCLE.lock().await;
        let _lifecycle = SYNC_LIFECYCLE.write().await;
        if let Some(task) = SYNC_TASK.lock().await.take() {
            task.handle.abort();
        }
        if let Some(task) = TYPING_TASK.lock().await.take() {
            task.handle.abort();
        }
        let clients = std::mem::replace(
            &mut *CLIENTS.write().await,
            std::mem::take(&mut self.clients),
        );
        for entry in clients.into_values() {
            // Do not await tasks owned by the test's current-thread runtime:
            // that runtime is paused while Drop joins the cleanup thread.
            entry.room_key_task.abort();
        }
        *NOTIFICATION_SETTINGS.write().await = std::mem::take(&mut self.notification_settings);
        *ACTIVE_USER.write().await = self.active.take();
        *PENDING.write().await = self.pending.take();
        *SESSION_RELOGIN.write().await = self.relogin.take();
        *SUBSCRIPTION_USER.write().await = self.subscription_user.take();
        std::mem::swap(
            &mut *ROOM_SUBSCRIPTION.lock().await,
            &mut self.subscriptions,
        );
        *VERIFICATION_SESSION.write().await = self.verification.take();
        *SYNC_TASK.lock().await = self.sync_task.take();
        *TYPING_TASK.lock().await = self.typing_task.take();
        let _publication = connection::sync_publication_lock();
        SYNC_GENERATION.store(self.sync_generation, Ordering::SeqCst);
        *SESSION_EXPIRY.write().unwrap_or_else(|e| e.into_inner()) = self.expiry;
        *CONNECTION_STATE.write().unwrap_or_else(|e| e.into_inner()) = self.connection.clone();
    }
}

impl Drop for AccountTestState {
    fn drop(&mut self) {
        // A separate runtime avoids nesting block_on inside #[tokio::test].
        // Joining keeps restoration inside ACCOUNT_TEST_LOCK, including unwind.
        // Saved clients/task handles remain on self, not in the cleanup runtime.
        std::thread::scope(|scope| {
            scope
                .spawn(|| {
                    tokio::runtime::Builder::new_current_thread()
                        .enable_all()
                        .build()
                        .expect("account test cleanup runtime")
                        .block_on(self.restore());
                })
                .join()
                .expect("account test state restoration");
        });
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn restores_account_state_during_unwind() {
        let _test_lock = ACCOUNT_TEST_LOCK.lock().await;
        let _original_state = AccountTestState::capture().await;
        *ACTIVE_USER.write().await = Some("@saved:example.org".into());
        *SUBSCRIPTION_USER.write().await = Some("@subscription:example.org".into());
        *SESSION_EXPIRY.write().unwrap() = Some(SessionExpiry::SoftLogout);
        *CONNECTION_STATE.write().unwrap() = ConnectionStatus::SessionExpired;
        let result = std::panic::AssertUnwindSafe(async {
            let _state = AccountTestState::capture().await;
            *ACTIVE_USER.write().await = Some("@temporary:example.org".into());
            *SUBSCRIPTION_USER.write().await = None;
            reset_connection_status();
            panic!("exercise account state restoration");
        })
        .catch_unwind()
        .await;
        assert!(result.is_err());
        assert_eq!(
            ACTIVE_USER.read().await.as_deref(),
            Some("@saved:example.org")
        );
        assert_eq!(
            SUBSCRIPTION_USER.read().await.as_deref(),
            Some("@subscription:example.org")
        );
        assert_eq!(
            *SESSION_EXPIRY.read().unwrap(),
            Some(SessionExpiry::SoftLogout)
        );
        assert!(matches!(
            get_connection_status(),
            ConnectionStatus::SessionExpired
        ));
    }
}
