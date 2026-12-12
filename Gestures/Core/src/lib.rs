mod four;
mod multi;
use four::{FourDoubleTap, Progress};
use multi::MultiFinger;

#[repr(C)]
#[derive(Clone, Copy)]
pub struct Contact {
    pub id: u32,
    pub down: u32,
    pub x: f64,
    pub y: f64,
}

#[repr(u32)]
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
enum Gesture {
    None = 0,
    TipLeft = 1,
    TipRight = 2,
    FourDoubleTap = 3,
    FirstFourTap = 4,
    ThreeTap = 5,
    FiveTap = 6,
    ThreeLeft = 7,
    ThreeRight = 8,
    ThreeUp = 9,
    ThreeDown = 10,
    FourLeft = 11,
    FourRight = 12,
    FourUp = 13,
    FourDown = 14,
    FiveLeft = 15,
    FiveRight = 16,
    FiveUp = 17,
    FiveDown = 18,
    TwoTap = 19,
    TwoLeft = 20,
    TwoRight = 21,
    TwoUp = 22,
    TwoDown = 23,
    TwoDoubleTap = 24,
    ThreeDoubleTap = 25,
    FiveDoubleTap = 26,
}

#[derive(Default)]
pub struct Recognizer {
    last_timestamp: Option<f64>,
    wait_for_release: bool,
    tip: TipState,
    four: FourDoubleTap,
    extra: MultiFinger,
}

impl Recognizer {
    fn observe(&mut self, contacts: &[Contact], timestamp: f64) -> Gesture {
        let valid_contacts = contacts.len() <= MAX_CONTACTS
            && contacts.iter().enumerate().all(|(index, contact)| {
                contact.down <= 1
                    && contact.x.is_finite()
                    && contact.y.is_finite()
                    && contacts[..index]
                        .iter()
                        .all(|earlier| earlier.id != contact.id)
            });
        let frame = Frame {
            timestamp,
            contacts,
            down_count: contacts.iter().filter(|contact| contact.down == 1).count(),
        };
        if !valid_contacts
            || !timestamp.is_finite()
            || self
                .last_timestamp
                .is_some_and(|previous| timestamp < previous)
        {
            self.reject_input(frame.down_count != 0);
            return Gesture::None;
        }
        self.last_timestamp = Some(timestamp);
        if self.wait_for_release {
            self.wait_for_release = frame.down_count != 0;
            return Gesture::None;
        }

        let (next_tip, tip_gesture) = self.tip.advance(&frame);
        self.tip = next_tip;
        let four_gesture = self.four.observe(&frame);
        let primary = if tip_gesture == Gesture::None {
            four_gesture
        } else {
            tip_gesture
        };
        let extra = self.extra.observe(&frame, primary, self.four.interval);
        if primary == Gesture::None {
            extra
        } else {
            primary
        }
    }

    fn reject_input(&mut self, wait_for_release: bool) {
        let interval = self.four.interval;
        let mask = self.extra.mask;
        *self = Self {
            wait_for_release,
            ..Self::default()
        };
        self.four.interval = interval;
        self.extra.mask = mask;
        self.four.progress = Progress::BrokenStream;
    }
}

struct Frame<'a> {
    timestamp: f64,
    contacts: &'a [Contact],
    down_count: usize,
}

impl Frame<'_> {
    fn down_contacts(&self) -> impl Iterator<Item = &Contact> {
        self.contacts.iter().filter(|contact| contact.down == 1)
    }

    fn sample(&self, id: u32) -> Option<&Contact> {
        self.contacts.iter().find(|contact| contact.id == id)
    }
}

#[derive(Clone, Copy, Default)]
struct Finger {
    id: u32,
    x: f64,
    y: f64,
    landed_at: f64,
}

impl Finger {
    fn new(contact: &Contact, timestamp: f64) -> Self {
        Self {
            id: contact.id,
            x: contact.x,
            y: contact.y,
            landed_at: timestamp,
        }
    }

    fn moved(self, contact: &Contact) -> bool {
        let dx = self.x - contact.x;
        let dy = self.y - contact.y;
        dx * dx + dy * dy > MAX_MOVEMENT * MAX_MOVEMENT
    }
}

#[derive(Clone, Copy, Default)]
enum TipState {
    #[default]
    Idle,
    Held(Finger),
    Tapping {
        anchor: Finger,
        tip: Finger,
        gesture: Gesture,
    },
    Rejected,
}

impl TipState {
    fn advance(self, frame: &Frame<'_>) -> (Self, Gesture) {
        let next = match (self, frame.down_count) {
            (_, 0) => Self::Idle,
            (Self::Idle, 1) => frame
                .down_contacts()
                .next()
                .map(|finger| Self::Held(Finger::new(finger, frame.timestamp)))
                .unwrap_or(Self::Rejected),
            (Self::Held(anchor), 1 | 2) => {
                let Some(held) = frame.sample(anchor.id) else {
                    return (Self::Rejected, Gesture::None);
                };
                if held.down == 0 || anchor.moved(held) {
                    return (Self::Rejected, Gesture::None);
                }
                match frame.down_contacts().find(|finger| finger.id != anchor.id) {
                    None => self,
                    Some(other) => {
                        let dx = other.x - held.x;
                        if frame.timestamp - anchor.landed_at < MIN_ANCHOR_TIME
                            || dx.abs() < MIN_SIDE_DISTANCE
                        {
                            return (Self::Rejected, Gesture::None);
                        }
                        let gesture = if dx < 0.0 {
                            Gesture::TipLeft
                        } else {
                            Gesture::TipRight
                        };
                        Self::Tapping {
                            anchor,
                            tip: Finger::new(other, frame.timestamp),
                            gesture,
                        }
                    }
                }
            }
            (
                Self::Tapping {
                    anchor,
                    tip,
                    gesture,
                },
                1 | 2,
            ) => {
                let anchor_still_held = frame
                    .sample(anchor.id)
                    .is_some_and(|sample| sample.down == 1 && !anchor.moved(sample));
                let tip_sample = frame.sample(tip.id);
                if !anchor_still_held
                    || tip_sample.is_some_and(|sample| tip.moved(sample))
                    || frame.timestamp - tip.landed_at > MAX_TIP_TIME
                {
                    return (Self::Rejected, Gesture::None);
                }
                match frame.down_count {
                    1 => return (Self::Held(anchor), gesture),
                    2 if tip_sample.is_some_and(|sample| sample.down == 1) => self,
                    _ => Self::Rejected,
                }
            }
            _ => Self::Rejected,
        };
        (next, Gesture::None)
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn pad_recognizer_create() -> *mut Recognizer {
    Box::into_raw(Box::new(Recognizer::default()))
}

/// # Safety
/// If non-null, the pointer must be an owned handle returned by pad_recognizer_create.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn pad_recognizer_destroy(recognizer: *mut Recognizer) {
    if !recognizer.is_null() {
        drop(unsafe { Box::from_raw(recognizer) });
    }
}

/// # Safety
/// If non-null, the pointer must be a live handle with exclusive access for this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn pad_recognizer_reset(recognizer: *mut Recognizer) {
    if let Some(recognizer) = unsafe { recognizer.as_mut() } {
        recognizer.reject_input(false);
    }
}

/// # Safety
/// A non-null recognizer must be live and exclusively accessible for this call.
/// A non-null contact pointer must reference count initialized contacts for this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn pad_recognizer_observe(
    recognizer: *mut Recognizer,
    contacts: *const Contact,
    count: usize,
    timestamp: f64,
) -> u32 {
    let Some(recognizer) = (unsafe { recognizer.as_mut() }) else {
        return Gesture::None as u32;
    };
    let contacts = match count {
        0 => &[],
        1..=MAX_CONTACTS if !contacts.is_null() => unsafe {
            std::slice::from_raw_parts(contacts, count)
        },
        _ => {
            recognizer.reject_input(true);
            return Gesture::None as u32;
        }
    };
    recognizer.observe(contacts, timestamp) as u32
}

#[cfg(test)]
mod tests;
const MAX_CONTACTS: usize = 32;
const MIN_ANCHOR_TIME: f64 = 0.060;
const MAX_TIP_TIME: f64 = 0.190;
const MIN_SIDE_DISTANCE: f64 = 0.060;
const MAX_MOVEMENT: f64 = 0.040;

/// # Safety
/// The handle must be null or a live recognizer owned by the caller.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn pad_four_progress(recognizer: *const Recognizer) -> u32 {
    unsafe { recognizer.as_ref() }.map_or(0, |r| r.four.progress as u32)
}

/// # Safety
/// The handle must be null or a live recognizer with exclusive access.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn pad_set_double_tap_interval(recognizer: *mut Recognizer, interval: f64) {
    if !interval.is_finite() {
        return;
    }
    if let Some(r) = unsafe { recognizer.as_mut() } {
        r.four.interval = interval.clamp(0.2, 1.2);
    }
}

/// # Safety
/// A non-null handle must be live and exclusively owned for the duration of this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn pad_set_multifinger_mask(recognizer: *mut Recognizer, mask: u32) {
    if let Some(recognizer) = unsafe { recognizer.as_mut() } {
        recognizer.extra = MultiFinger::default();
        recognizer.extra.mask = mask;
    }
}
