//! [yapomogu] Which Windows session the service serves.
//!
//! When the client works over RDP, a technician's RustDesk offers a choice of sessions («Консоль» or the
//! user's RDP session). Stock RustDesk then keeps the picked session for good: after «Консоль» (nobody
//! there, an error) every next request window opened in the console, and the client in the RDP session
//! never saw it. The picked session is kept only while somebody is connected; once nobody has been
//! connected for [RELEASE_AFTER], the service goes back to the session Windows reports as active.

use std::time::Duration;

/// Idle time before a picked session is released: longer than the reconnect after a session switch.
pub const RELEASE_AFTER: Duration = Duration::from_secs(30);

/// True when the service should forget the session a technician picked and follow the active one.
/// `picked` — the session chosen by the technician (if any); `serving` — the one the server runs in;
/// `active` — the session Windows reports now; `connections` — live remote connections (None — unknown);
/// `idle` — how long there have been none.
pub fn release_picked_session(
    picked: Option<u32>,
    serving: u32,
    active: u32,
    connections: Option<usize>,
    idle: Duration,
) -> bool {
    picked == Some(serving) && active != serving && connections == Some(0) && idle >= RELEASE_AFTER
}

#[cfg(test)]
mod tests {
    use super::*;

    const LONG: Duration = Duration::from_secs(31);

    #[test]
    fn picked_console_is_released_when_nobody_is_connected() {
        assert!(release_picked_session(Some(1), 1, 3, Some(0), LONG));
    }

    #[test]
    fn kept_while_a_technician_is_connected_or_just_switched() {
        assert!(!release_picked_session(Some(1), 1, 3, Some(1), LONG));
        assert!(!release_picked_session(Some(1), 1, 3, Some(0), Duration::from_secs(5)));
    }

    #[test]
    fn kept_when_the_count_is_unknown() {
        assert!(!release_picked_session(Some(1), 1, 3, None, LONG));
    }

    #[test]
    fn nothing_to_release() {
        assert!(!release_picked_session(None, 1, 3, Some(0), LONG)); // not picked: stock logic switches
        assert!(!release_picked_session(Some(3), 3, 3, Some(0), LONG)); // picked the active one
    }
}
