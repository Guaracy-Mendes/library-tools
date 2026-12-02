use crate::state::SharedState;
use lapin::types::FieldTable;
use tokio::{
    task::JoinHandle,
    time::{sleep, Duration},
};
use tracing::{error, warn};

pub fn spawn_outbox_worker(state: SharedState) -> JoinHandle<()> {
    tokio::spawn(async move {
        loop {
            match state.repository.fetch_outbox_batch(100).await {
                Ok(rows) if rows.is_empty() => {
                    sleep(Duration::from_millis(500)).await;
                }
                Ok(rows) => {
                    for row in rows {
                        let result = state
                            .rabbitmq
                            .publish_json(
                                &state.settings.rabbitmq_event_exchange,
                                &format!("notification.{}", row.event_name),
                                &row.payload,
                                FieldTable::default(),
                            )
                            .await;

                        match result {
                            Ok(()) => {
                                if let Err(error) =
                                    state.repository.mark_outbox_published(row.id).await
                                {
                                    error!(outbox_id = %row.id, %error, "failed to mark outbox event published");
                                }
                            }
                            Err(error) => {
                                warn!(outbox_id = %row.id, %error, "failed to publish outbox event");
                                if let Err(repository_error) = state
                                    .repository
                                    .mark_outbox_failed(row.id, &error.to_string())
                                    .await
                                {
                                    error!(outbox_id = %row.id, %repository_error, "failed to record outbox failure");
                                }
                            }
                        }
                    }
                }
                Err(error) => {
                    error!(%error, "failed to fetch notification outbox batch");
                    sleep(Duration::from_secs(2)).await;
                }
            }
        }
    })
}
