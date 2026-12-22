//! Notifications and the unread badge (docs/DESKTOP.md, "Notifications").
//!
//! The techat page in the window asks its own server what to notify
//! (`GET /desktop/notifications`, with the session cookie it already has)
//! and hands the answer to the app through `desktop_notify`, the one command
//! a server page may call. Everything here treats that answer as untrusted:
//! the server can make the app show a notification and set a number, and
//! nothing else. Titles and bodies are cut to size, an address must be a
//! path on the server in use, at most `MAX_ITEMS_PER_CALL` items are taken
//! from one call and at most `MAX_SHOWN_PER_MINUTE` are shown in a minute;
//! the rest are counted and become one "5 more messages" when the minute is
//! over (`more_summary`).

use serde::Deserialize;
use std::collections::{HashMap, VecDeque};
use std::time::{Duration, Instant};
use url::Url;

/// The most items one call may bring; the rest are dropped.
pub const MAX_ITEMS_PER_CALL: usize = 20;
/// The most notifications shown in any minute; more are dropped.
pub const MAX_SHOWN_PER_MINUTE: usize = 10;
/// How many shown ids, and click addresses, are remembered.
const REMEMBERED: usize = 200;
const TITLE_MAX: usize = 120;
const BODY_MAX: usize = 240;
const ID_MAX: usize = 80;
const URL_MAX: usize = 2048;
/// The largest number the badge shows.
pub const BADGE_MAX: i64 = 99_999;

/// One item of `GET /desktop/notifications`, as the page hands it over.
#[derive(Debug, Clone, Deserialize, PartialEq)]
pub struct Item {
    pub id: String,
    pub title: String,
    #[serde(default)]
    pub body: String,
    pub url: String,
    /// The room's slug.
    #[serde(default)]
    pub room: Option<String>,
    /// The thread a person would be looking at, or none for the room.
    #[serde(default)]
    pub thread: Option<i64>,
}

/// An item fit to show, or none: an id, a title and a path on this server
/// are required; text is cut to size, control characters become spaces and
/// invisible format characters are taken out (`is_invisible`).
pub fn sanitize(item: Item) -> Option<Item> {
    let id = clean(&item.id, ID_MAX);
    let title = clean(&item.title, TITLE_MAX);
    if id.is_empty() || title.is_empty() || !is_server_path(&item.url) {
        return None;
    }
    let room = item
        .room
        .map(|r| clean(&r, ID_MAX))
        .filter(|r| !r.is_empty());
    Some(Item {
        id,
        title,
        body: clean(&item.body, BODY_MAX),
        url: item.url,
        room,
        thread: item.thread.filter(|t| *t > 0),
    })
}

/// Characters a notification never shows: the bidi embeddings, overrides,
/// isolates and marks, which can make a title display reversed or pass for
/// another name, and the zero-width space, non-joiner and byte order mark.
/// The zero-width joiner stays: emoji need it. The same set as
/// `Techat.Push.Payload.visible/1`.
fn is_invisible(c: char) -> bool {
    matches!(
        c,
        '\u{202A}'..='\u{202E}'
            | '\u{2066}'..='\u{2069}'
            | '\u{200E}'
            | '\u{200F}'
            | '\u{061C}'
            | '\u{200B}'
            | '\u{200C}'
            | '\u{FEFF}'
    )
}

fn clean(text: &str, max: usize) -> String {
    let plain: String = text
        .chars()
        .filter(|c| !is_invisible(*c))
        .map(|c| if c.is_control() { ' ' } else { c })
        .collect();
    let plain = plain.trim();
    if plain.chars().count() <= max {
        return plain.to_string();
    }
    let mut cut: String = plain.chars().take(max - 1).collect();
    cut = cut.trim_end().to_string();
    cut.push('…');
    cut
}

/// A path on the server: one `/`, never `//` or `/\`, no spaces or control
/// characters, not too long. The same rule as `Techat.Push.Payload.path!/1`.
pub fn is_server_path(path: &str) -> bool {
    let bytes = path.as_bytes();
    !path.is_empty()
        && path.len() <= URL_MAX
        && bytes[0] == b'/'
        && !matches!(bytes.get(1), Some(b'/') | Some(b'\\'))
        && path
            .chars()
            .all(|c| !c.is_control() && c != ' ' && c != '\\')
}

/// The address a click opens: `path` on `origin`, and only there.
pub fn click_target(origin: &str, path: &str) -> Option<Url> {
    if !is_server_path(path) {
        return None;
    }
    let base = Url::parse(origin).ok()?;
    let url = base.join(path).ok()?;
    (url.origin() == base.origin()).then_some(url)
}

/// The room and thread a page shows, from its address: `/rooms/<slug>` and
/// `/rooms/<slug>/threads/<id>`. None for any other page.
pub fn page_shows(url: &Url) -> Option<(String, Option<i64>)> {
    let mut parts = url.path_segments()?;
    if parts.next()? != "rooms" {
        return None;
    }
    let slug = parts.next().filter(|s| !s.is_empty())?.to_string();
    let thread = match (parts.next(), parts.next()) {
        (Some("threads"), Some(id)) => id.parse().ok(),
        _ => None,
    };
    Some((slug, thread))
}

/// True when the item is about what the focused window shows, so it is not
/// shown: the page's own rule for Web Push (`TechatWeb.Presence.viewing?/3`).
/// The room must be on screen; for an item in a thread, that thread must be
/// open.
pub fn on_screen(item: &Item, page: Option<&Url>, focused: bool) -> bool {
    let (Some(room), Some(page), true) = (item.room.as_deref(), page, focused) else {
        return false;
    };
    match page_shows(page) {
        Some((slug, open_thread)) if slug == room => match item.thread {
            None => true,
            Some(thread) => open_thread == Some(thread),
        },
        _ => false,
    }
}

/// Whether the app asks to hear of clicks. Asking makes the notification
/// plugin track every notification: on Windows until its toast leaves the
/// screen, on Linux on one shared connection, both bounded. On macOS it
/// parks a thread per notification until the notification is clicked or
/// leaves Notification Center, so threads would pile up for as long as the
/// app runs; there the app does not ask, and a click only brings techat
/// forward (the system does that), without opening the room.
pub const CLICKS_TRACKED: bool = !cfg!(target_os = "macos");

/// The most passed-over messages the server counts (`DesktopFeed`).
const SKIP_COUNTED: u32 = 200;

/// One notification for what came while the computer slept or the app sat
/// idle: "12 new messages while you were away", opening the server's start
/// page. None when nothing was passed over.
pub fn away_summary(skipped: u32, more: bool, seq: u32) -> Option<Item> {
    if skipped == 0 {
        return None;
    }
    let skipped = skipped.min(SKIP_COUNTED);
    let body = if more {
        format!("More than {skipped} new messages while you were away")
    } else if skipped == 1 {
        "1 new message while you were away".to_string()
    } else {
        format!("{skipped} new messages while you were away")
    };
    Some(Item {
        id: format!("away-{seq}"),
        title: "techat".to_string(),
        body,
        url: "/".to_string(),
        room: None,
        thread: None,
    })
}

/// One notification for what the limit of `MAX_SHOWN_PER_MINUTE` held
/// back: "5 more messages", opening the server's start page. Shown once the
/// minute has room again (`Shown::take_dropped`). None when nothing was.
pub fn more_summary(dropped: u32, seq: u32) -> Option<Item> {
    let body = match dropped {
        0 => return None,
        1 => "1 more message".to_string(),
        n => format!("{n} more messages"),
    };
    Some(Item {
        id: format!("more-{seq}"),
        title: "techat".to_string(),
        body,
        url: "/".to_string(),
        room: None,
        thread: None,
    })
}

/// The badge for an unread total: none at zero (which clears it), at most
/// `BADGE_MAX`.
pub fn badge_count(unread: i64) -> Option<i64> {
    (unread > 0).then(|| unread.min(BADGE_MAX))
}

/// What the app remembers of the notifications it showed: their ids, so an
/// item handed over twice shows once; when, for the limit per minute; and
/// the address each one opens, by the notification's number.
#[derive(Default)]
pub struct Shown {
    ids: VecDeque<String>,
    times: VecDeque<Instant>,
    targets: HashMap<i32, (String, String)>,
    order: VecDeque<i32>,
    next: i32,
    /// How many the limit held back, by server, not yet summed up.
    dropped: HashMap<String, u32>,
}

impl Shown {
    /// Takes an item to show at `now`: its notification number, or none
    /// when it was shown before or the limit per minute is reached.
    /// One held back by the limit is counted for `take_dropped`.
    pub fn admit(&mut self, item: &Item, origin: &str, now: Instant) -> Option<i32> {
        if self.ids.iter().any(|id| id == &item.id) {
            return None;
        }
        if !self.has_room(now) {
            let count = self.dropped.entry(origin.to_string()).or_insert(0);
            *count = count.saturating_add(1);
            return None;
        }
        self.times.push_back(now);
        self.ids.push_back(item.id.clone());
        if self.ids.len() > REMEMBERED {
            self.ids.pop_front();
        }
        self.next = self.next.wrapping_add(1).max(1);
        let number = self.next;
        self.targets
            .insert(number, (origin.to_string(), item.url.clone()));
        self.order.push_back(number);
        if self.order.len() > REMEMBERED {
            if let Some(old) = self.order.pop_front() {
                self.targets.remove(&old);
            }
        }
        Some(number)
    }

    /// Whether one more may be shown at `now`, forgetting what is older
    /// than a minute.
    fn has_room(&mut self, now: Instant) -> bool {
        while self
            .times
            .front()
            .is_some_and(|t| now.duration_since(*t) >= Duration::from_secs(60))
        {
            self.times.pop_front();
        }
        self.times.len() < MAX_SHOWN_PER_MINUTE
    }

    /// How many the limit held back for `origin`, once the minute has room
    /// for their summary (`more_summary`); zero before then, or when none
    /// were. Counted once.
    pub fn take_dropped(&mut self, origin: &str, now: Instant) -> u32 {
        if !self.dropped.contains_key(origin) || !self.has_room(now) {
            return 0;
        }
        self.dropped.remove(origin).unwrap_or(0)
    }

    /// The origin and path a notification opens.
    pub fn target(&self, number: i32) -> Option<(String, String)> {
        self.targets.get(&number).cloned()
    }
}

/// A 16-pixel dot in the danger color, the Windows taskbar's sign of unread
/// messages (Windows has no badge number for an app).
#[cfg_attr(not(target_os = "windows"), allow(dead_code))]
pub fn dot_icon() -> (Vec<u8>, u32, u32) {
    const SIZE: u32 = 16;
    let mut rgba = Vec::with_capacity((SIZE * SIZE * 4) as usize);
    let center = (SIZE as f32 - 1.0) / 2.0;
    for y in 0..SIZE {
        for x in 0..SIZE {
            let d = ((x as f32 - center).powi(2) + (y as f32 - center).powi(2)).sqrt();
            let alpha = (7.5 - d).clamp(0.0, 1.0);
            rgba.extend_from_slice(&[0xbe, 0x22, 0x22, (alpha * 255.0) as u8]);
        }
    }
    (rgba, SIZE, SIZE)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn item(room: &str, thread: Option<i64>) -> Item {
        Item {
            id: "message-1".into(),
            title: "Sam in #general".into(),
            body: "Hello".into(),
            url: format!("/rooms/{room}?at=1"),
            room: Some(room.into()),
            thread,
        }
    }

    fn page(path: &str) -> Url {
        Url::parse(&format!("https://techat.example.org{path}")).unwrap()
    }

    #[test]
    fn a_room_item_is_not_shown_while_its_room_is_on_screen_and_focused() {
        let it = item("general", None);
        assert!(on_screen(&it, Some(&page("/rooms/general")), true));
        assert!(on_screen(&it, Some(&page("/rooms/general?at=4")), true));
        // A thread open in the same room still shows the room.
        assert!(on_screen(
            &it,
            Some(&page("/rooms/general/threads/9")),
            true
        ));
    }

    #[test]
    fn it_is_shown_when_the_window_has_no_focus_or_shows_something_else() {
        let it = item("general", None);
        assert!(!on_screen(&it, Some(&page("/rooms/general")), false));
        assert!(!on_screen(&it, Some(&page("/rooms/random")), true));
        assert!(!on_screen(&it, Some(&page("/rooms/general-2")), true));
        assert!(!on_screen(
            &it,
            Some(&page("/settings/notifications")),
            true
        ));
        assert!(!on_screen(&it, Some(&page("/")), true));
        assert!(!on_screen(&it, None, true));
    }

    #[test]
    fn a_thread_item_needs_that_thread_open() {
        let it = item("general", Some(9));
        assert!(on_screen(
            &it,
            Some(&page("/rooms/general/threads/9")),
            true
        ));
        assert!(!on_screen(&it, Some(&page("/rooms/general")), true));
        assert!(!on_screen(
            &it,
            Some(&page("/rooms/general/threads/10")),
            true
        ));
        assert!(!on_screen(
            &it,
            Some(&page("/rooms/general/threads/9")),
            false
        ));
    }

    #[test]
    fn an_item_without_a_room_is_always_shown() {
        let mut it = item("general", None);
        it.room = None;
        assert!(!on_screen(&it, Some(&page("/rooms/general")), true));
    }

    #[test]
    fn only_a_path_on_the_server_is_opened() {
        assert!(is_server_path("/rooms/general?at=3"));
        assert!(is_server_path("/"));
        for bad in [
            "",
            "rooms",
            "//evil.example/x",
            "/\\evil.example",
            "https://evil.example/",
            "javascript:alert(1)",
            "/a b",
            "/a\nb",
        ] {
            assert!(!is_server_path(bad), "{bad:?}");
        }
        assert!(!is_server_path(&format!("/{}", "a".repeat(URL_MAX))));

        let origin = "http://127.0.0.1:53817";
        assert_eq!(
            click_target(origin, "/rooms/general/threads/4?at=5")
                .unwrap()
                .as_str(),
            "http://127.0.0.1:53817/rooms/general/threads/4?at=5"
        );
        assert!(click_target(origin, "//evil.example/").is_none());
        assert!(click_target("not a url", "/").is_none());
    }

    #[test]
    fn sanitize_cuts_text_and_refuses_what_it_cannot_show() {
        let long = Item {
            id: "message-2".into(),
            title: "t".repeat(500),
            body: "line one\nline two\u{7}".into(),
            url: "/rooms/general".into(),
            room: Some("general".into()),
            thread: Some(-3),
        };
        let clean = sanitize(long).unwrap();
        assert_eq!(clean.title.chars().count(), TITLE_MAX);
        assert!(clean.title.ends_with('…'));
        assert_eq!(clean.body, "line one line two");
        assert_eq!(clean.thread, None);

        let mut no_url = item("general", None);
        no_url.url = "https://evil.example/".into();
        assert!(sanitize(no_url).is_none());
        let mut no_title = item("general", None);
        no_title.title = " \n ".into();
        assert!(sanitize(no_title).is_none());
    }

    #[test]
    fn direction_overrides_and_zero_width_characters_are_taken_out() {
        let family = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}";
        let it = Item {
            id: "message-5\u{202E}".into(),
            title: "Sam\u{202E}\u{2066} in #general\u{200F}\u{061C}".into(),
            body: format!(
                "pay\u{200B}\u{200C}\u{FEFF}\u{202D}now\u{2069}\u{200E}\u{202A}\u{202B}\u{202C}\u{2067}\u{2068} {family}"
            ),
            url: "/rooms/general".into(),
            room: Some("gen\u{202E}eral".into()),
            thread: None,
        };
        let clean = sanitize(it).unwrap();
        assert_eq!(clean.title, "Sam in #general");
        assert_eq!(clean.body, format!("paynow {family}"));
        assert_eq!(clean.id, "message-5");
        assert_eq!(clean.room.as_deref(), Some("general"));
        // Nothing but invisible characters is no title.
        let mut blank = item("general", None);
        blank.title = "\u{202E}\u{200B}\u{FEFF}".into();
        assert!(sanitize(blank).is_none());
    }

    #[test]
    fn each_item_shows_once_and_at_most_ten_a_minute() {
        let mut shown = Shown::default();
        let origin = "https://techat.example.org";
        let start = Instant::now();
        let first = item("general", None);
        let number = shown.admit(&first, origin, start).unwrap();
        assert_eq!(shown.admit(&first, origin, start), None);
        assert_eq!(
            shown.target(number),
            Some((origin.to_string(), "/rooms/general?at=1".to_string()))
        );

        for n in 2..=MAX_SHOWN_PER_MINUTE {
            let mut it = item("general", None);
            it.id = format!("message-{n}");
            assert!(shown.admit(&it, origin, start).is_some());
        }
        let mut one_more = item("general", None);
        one_more.id = "message-99".into();
        assert_eq!(shown.admit(&one_more, origin, start), None);
        let later = start + Duration::from_secs(61);
        assert!(shown.admit(&one_more, origin, later).is_some());
    }

    #[test]
    fn what_the_limit_dropped_is_counted_and_summed_up_once_the_minute_ends() {
        let mut shown = Shown::default();
        let origin = "https://techat.example.org";
        let other = "http://127.0.0.1:4000";
        let start = Instant::now();
        let numbered = |n: usize| {
            let mut it = item("general", None);
            it.id = format!("message-{n}");
            it
        };
        for n in 0..15 {
            let admitted = shown.admit(&numbered(n), origin, start).is_some();
            assert_eq!(admitted, n < MAX_SHOWN_PER_MINUTE, "item {n}");
        }
        // A repeat is not counted as dropped.
        assert_eq!(shown.admit(&numbered(0), origin, start), None);
        // Nothing to sum up while the minute lasts.
        assert_eq!(
            shown.take_dropped(origin, start + Duration::from_secs(30)),
            0
        );
        // Another server's count is its own.
        assert_eq!(
            shown.take_dropped(other, start + Duration::from_secs(61)),
            0
        );
        let later = start + Duration::from_secs(61);
        assert_eq!(shown.take_dropped(origin, later), 5);
        // Once.
        assert_eq!(shown.take_dropped(origin, later), 0);

        let summary = more_summary(5, 1).unwrap();
        assert_eq!(summary.title, "techat");
        assert_eq!(summary.body, "5 more messages");
        assert_eq!(summary.url, "/");
        assert_eq!(summary.room, None);
        assert!(shown.admit(&summary, origin, later).is_some());
        assert_eq!(more_summary(1, 2).unwrap().body, "1 more message");
        assert_eq!(more_summary(0, 3), None);
        assert_ne!(
            more_summary(2, 4).unwrap().id,
            more_summary(2, 5).unwrap().id
        );
    }

    #[test]
    fn what_came_while_away_is_one_notification() {
        assert_eq!(away_summary(0, false, 1), None);
        let one = away_summary(1, false, 1).unwrap();
        assert_eq!(one.body, "1 new message while you were away");
        let many = away_summary(12, false, 2).unwrap();
        assert_eq!(many.title, "techat");
        assert_eq!(many.body, "12 new messages while you were away");
        assert_eq!(many.url, "/");
        assert_eq!(many.room, None);
        assert_ne!(one.id, many.id);
        let lots = away_summary(200, true, 3).unwrap();
        assert_eq!(lots.body, "More than 200 new messages while you were away");
        assert_eq!(
            away_summary(u32::MAX, false, 4).unwrap().body,
            "200 new messages while you were away"
        );
        // It is never hidden as "on screen": it is about no room.
        assert!(!on_screen(
            &many,
            Some(&Url::parse("https://t.example/").unwrap()),
            true
        ));
    }

    #[test]
    fn the_badge_clears_at_zero_and_is_capped() {
        assert_eq!(badge_count(0), None);
        assert_eq!(badge_count(-4), None);
        assert_eq!(badge_count(3), Some(3));
        assert_eq!(badge_count(1_000_000), Some(BADGE_MAX));
    }

    #[test]
    fn the_dot_is_a_filled_circle() {
        let (rgba, w, h) = dot_icon();
        assert_eq!(rgba.len(), (w * h * 4) as usize);
        let alpha = |x: u32, y: u32| rgba[((y * w + x) * 4 + 3) as usize];
        assert_eq!(alpha(8, 8), 255);
        assert_eq!(alpha(0, 0), 0);
    }

    #[test]
    fn an_item_reads_what_the_server_sends() {
        let items: Vec<Item> = serde_json::from_str(
            r#"[{"id":"message-3","title":"Sam in #general","body":"Hi","url":"/rooms/general?at=3","tag":"room-1","room":"general","thread":null},
                {"id":"message-4","title":"Sam in #general","url":"/rooms/general/threads/3?at=4","room":"general","thread":3}]"#,
        )
        .unwrap();
        assert_eq!(items.len(), 2);
        assert_eq!(items[0].thread, None);
        assert_eq!(items[1].thread, Some(3));
        assert_eq!(items[1].body, "");
    }
}
