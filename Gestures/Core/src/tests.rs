use super::{Contact, Gesture, Recognizer};
use Gesture::{FirstFourTap, FourDoubleTap, None, TipLeft, TipRight};

fn tap_n(r: &mut Recognizer, n: u32, time: f64, shift: f64) -> Gesture {
    let points = (0..n)
        .map(|i| contact(i + 1, 0.19 + f64::from(i) * 0.09 + shift, 0.52))
        .collect::<Vec<_>>();
    r.observe(&points[..1], time);
    r.observe(&points, time + 0.02);
    r.observe(&points[..1], time + 0.075);
    r.observe(&[], time + 0.09)
}

#[test]
fn light_tap_pairs_require_matching_count_location_and_deadline() {
    for (n, single, double) in [
        (2, Gesture::TwoTap, Gesture::TwoDoubleTap),
        (3, Gesture::ThreeTap, Gesture::ThreeDoubleTap),
        (5, Gesture::FiveTap, Gesture::FiveDoubleTap),
    ] {
        let mut r = Recognizer::default();
        r.extra.mask = 1 << double as u32;
        assert_eq!(tap_n(&mut r, n, 0.0, 0.0), single);
        assert_eq!(tap_n(&mut r, n, 0.20, 0.025), double);
        assert_eq!(tap_n(&mut r, n, 0.4, 0.0), single);
        assert_eq!(tap_n(&mut r, n, 0.65, 0.25), single);
        assert_eq!(tap_n(&mut r, n, 1.4, 0.25), single);
        assert_eq!(tap_n(&mut r, n, 1.50, 0.25), None);
        r.reject_input(false);
        assert_eq!(tap_n(&mut r, n, 1.70, 0.25), single);
        tap_n(&mut r, if n == 2 { 3 } else { 2 }, 1.9, 0.25);
        assert_eq!(tap_n(&mut r, n, 2.1, 0.25), single);
        r.extra.mask = 1 << single as u32;
        assert_eq!(tap_n(&mut r, n, 3.0, 0.0), single);
        assert_eq!(tap_n(&mut r, n, 3.2, 0.0), single);
    }
}

fn contact(id: u32, x: f64, y: f64) -> Contact {
    Contact { id, down: 1, x, y }
}

#[test]
fn three_finger_pair_survives_one_missing_frame_and_a_new_path_id() {
    let mut r = Recognizer::default();
    r.extra.mask = 1 << Gesture::ThreeDoubleTap as u32;
    let mut down = [
        contact(1, 0.19, 0.5),
        contact(2, 0.28, 0.5),
        contact(3, 0.37, 0.5),
    ];
    r.observe(&down, 0.0);
    r.observe(&down[..2], 0.012);
    down[2].id = 91;
    r.observe(&down, 0.022);
    assert_eq!(r.observe(&[], 0.071), Gesture::ThreeTap);
    assert_eq!(tap_n(&mut r, 3, 0.21, 0.0), Gesture::ThreeDoubleTap);
}

const ANCHOR: Contact = Contact {
    id: 1,
    down: 1,
    x: 0.5,
    y: 0.5,
};
const LEFT: Contact = Contact {
    id: 2,
    down: 1,
    x: 0.33,
    y: 0.51,
};
const RIGHT: Contact = Contact {
    id: 3,
    down: 1,
    x: 0.67,
    y: 0.51,
};
const FOUR: [Contact; 4] = [
    LEFT,
    ANCHOR,
    RIGHT,
    Contact {
        id: 4,
        down: 1,
        x: 0.85,
        y: 0.5,
    },
];

fn tap_four(recognizer: &mut Recognizer, start: f64) -> Gesture {
    assert_eq!(recognizer.observe(&FOUR[..2], start), None);
    assert_eq!(recognizer.observe(&FOUR, start + 0.03), None);
    assert_eq!(recognizer.observe(&FOUR[..3], start + 0.08), None);
    recognizer.observe(&[], start + 0.10)
}

#[test]
fn tip_taps_resolve_the_side_and_can_repeat_with_the_same_anchor() {
    let mut recognizer = Recognizer::default();
    assert_eq!(recognizer.observe(&[ANCHOR], 1.0), None);
    assert_eq!(recognizer.observe(&[LEFT, ANCHOR], 1.10), None);
    assert_eq!(recognizer.observe(&[ANCHOR], 1.16), TipLeft);
    assert_eq!(recognizer.observe(&[ANCHOR, RIGHT], 1.20), None);
    assert_eq!(recognizer.observe(&[ANCHOR], 1.26), TipRight);
    assert_eq!(recognizer.observe(&[], 1.28), None);
}

#[test]
fn simultaneous_two_finger_tap_does_not_switch_tabs() {
    let mut recognizer = Recognizer::default();
    assert_eq!(recognizer.observe(&[ANCHOR], 1.0), None);
    assert_eq!(recognizer.observe(&[ANCHOR, RIGHT], 1.02), None);
    assert_eq!(recognizer.observe(&[ANCHOR], 1.08), None);
    assert_eq!(recognizer.observe(&[], 1.10), None);
}

#[test]
fn a_third_finger_or_a_moving_anchor_cancels_the_tip_tap() {
    let mut recognizer = Recognizer::default();
    assert_eq!(recognizer.observe(&[ANCHOR], 1.0), None);
    assert_eq!(recognizer.observe(&[ANCHOR, LEFT], 1.10), None);
    assert_eq!(recognizer.observe(&[ANCHOR, LEFT, RIGHT], 1.12), None);
    assert_eq!(recognizer.observe(&[ANCHOR], 1.16), None);
    assert_eq!(recognizer.observe(&[], 1.18), None);
    assert_eq!(recognizer.observe(&[ANCHOR], 2.0), None);
    assert_eq!(recognizer.observe(&[contact(1, 0.65, 0.5)], 2.03), None);
    assert_eq!(recognizer.observe(&[ANCHOR, RIGHT], 2.12), None);
    assert_eq!(recognizer.observe(&[ANCHOR], 2.16), None);
}

#[test]
fn final_touch_position_counts_toward_motion() {
    let mut recognizer = Recognizer::default();
    assert_eq!(recognizer.observe(&[ANCHOR], 1.0), None);
    assert_eq!(recognizer.observe(&[ANCHOR, LEFT], 1.10), None);
    let moved_after_last_frame = Contact {
        down: 0,
        x: 0.19,
        ..LEFT
    };
    assert_eq!(
        recognizer.observe(&[ANCHOR, moved_after_last_frame], 1.15),
        None
    );
}

#[test]
fn four_finger_double_tap_fires_once_and_only_after_all_fingers_lift() {
    let mut recognizer = Recognizer::default();
    assert_eq!(tap_four(&mut recognizer, 1.0), FirstFourTap);
    assert_eq!(tap_four(&mut recognizer, 1.24), FourDoubleTap);
    assert_eq!(tap_four(&mut recognizer, 1.46), FirstFourTap);
}

#[test]
fn a_slow_or_interrupted_double_tap_cannot_close_a_window() {
    let mut recognizer = Recognizer::default();
    assert_eq!(tap_four(&mut recognizer, 1.0), FirstFourTap);
    assert_eq!(tap_four(&mut recognizer, 1.65), FirstFourTap);
    assert_eq!(recognizer.observe(&[ANCHOR], 1.81), None);
    assert_eq!(recognizer.observe(&[], 1.85), None);
    assert_eq!(tap_four(&mut recognizer, 1.93), FirstFourTap);
}

#[test]
fn neither_a_four_finger_swipe_nor_a_fifth_finger_qualifies() {
    let mut recognizer = Recognizer::default();
    assert_eq!(recognizer.observe(&FOUR, 1.0), None);
    let swipe = FOUR.map(|finger| Contact { y: 0.75, ..finger });
    assert_eq!(recognizer.observe(&swipe, 1.04), None);
    assert_eq!(recognizer.observe(&[], 1.10), None);
    assert_eq!(recognizer.observe(&FOUR, 2.0), None);
    let five = [FOUR[0], FOUR[1], FOUR[2], FOUR[3], contact(5, 0.15, 0.5)];
    assert_eq!(recognizer.observe(&five, 2.03), None);
    assert_eq!(recognizer.observe(&FOUR, 2.07), None);
    assert_eq!(recognizer.observe(&[], 2.10), None);
}

#[test]
fn four_fingers_must_overlap_and_land_close_together() {
    let mut recognizer = Recognizer::default();
    assert_eq!(recognizer.observe(&FOUR[..3], 1.0), None);
    assert_eq!(recognizer.observe(&FOUR[1..], 1.04), None);
    assert_eq!(recognizer.observe(&[], 1.08), None);
    assert_eq!(recognizer.observe(&FOUR[..3], 2.0), None);
    assert_eq!(recognizer.observe(&FOUR, 2.14), None);
    assert_eq!(recognizer.observe(&[], 2.18), None);
}

#[test]
fn a_timestamp_discontinuity_discards_a_pending_four_finger_tap() {
    let mut recognizer = Recognizer::default();
    assert_eq!(tap_four(&mut recognizer, 3.0), FirstFourTap);
    assert_eq!(recognizer.observe(&[], 1.0), None);
    assert_eq!(tap_four(&mut recognizer, 1.2), FirstFourTap);
}

#[test]
fn a_short_contact_dropout_preserves_a_four_finger_tap() {
    for relabel in [false, true] {
        let mut r = Recognizer::default();
        r.observe(&FOUR, 0.0);
        r.observe(&FOUR[..3], 0.025);
        let mut recovered = FOUR;
        if relabel {
            recovered[3].id = 77;
        }
        recovered[3].x += 0.008;
        r.observe(&recovered, 0.037);
        assert_eq!(r.observe(&[], 0.095), FirstFourTap);
        assert_eq!(tap_four(&mut r, 0.24), FourDoubleTap);
    }
}

#[test]
fn a_brief_tail_contact_between_taps_does_not_replace_the_first_tap() {
    let mut r = Recognizer::default();
    assert_eq!(tap_four(&mut r, 0.0), FirstFourTap);
    r.observe(&FOUR[..1], 0.12);
    assert_eq!(r.observe(&[], 0.128), None);
    assert_eq!(tap_four(&mut r, 0.29), FourDoubleTap);
}

#[test]
fn four_tap_ignores_post_lift_positions_and_pairs_only_similar_locations() {
    let mut r = Recognizer::default();
    r.observe(&FOUR, 0.0);
    r.observe(&FOUR, 0.045);
    let after_lift = FOUR.map(|p| Contact {
        down: 0,
        x: 0.0,
        y: 0.0,
        ..p
    });
    assert_eq!(r.observe(&after_lift, 0.1), FirstFourTap);
    let far = FOUR.map(|p| Contact { y: p.y + 0.35, ..p });
    r.observe(&far, 0.25);
    r.observe(&far, 0.29);
    assert_eq!(r.observe(&[], 0.33), FirstFourTap);
}

#[test]
fn a_spurious_empty_frame_does_not_count_as_a_second_strike() {
    let mut r = Recognizer::default();
    r.observe(&FOUR, 0.0);
    r.observe(&FOUR, 0.034);
    assert_eq!(r.observe(&[], 0.042), FirstFourTap);
    r.observe(&FOUR, 0.051);
    r.observe(&FOUR, 0.065);
    assert_eq!(r.observe(&[], 0.082), None);
    assert_eq!(tap_four(&mut r, 0.27), FourDoubleTap);
}

#[test]
fn a_slow_natural_double_tap_and_staggered_release_can_match() {
    let mut r = Recognizer::default();
    assert_eq!(tap_four(&mut r, 0.0), FirstFourTap);
    r.observe(&FOUR[..2], 0.55);
    r.observe(&FOUR, 0.605);
    r.observe(&FOUR[..2], 0.67);
    r.observe(&FOUR[..1], 0.71);
    assert_eq!(r.observe(&[], 0.76), FourDoubleTap);
}

#[test]
fn configurable_swipe_matches_only_the_requested_direction_and_count() {
    let mut recognizer = Recognizer::default();
    recognizer.extra.mask = 1 << 8;
    let start = [
        contact(1, 0.2, 0.4),
        contact(2, 0.4, 0.5),
        contact(3, 0.6, 0.4),
    ];
    for (time, dx, dy, expected) in [
        (1.0, 0.18, 0.02, 8),
        (2.0, -0.18, 0.0, 0),
        (3.0, 0.16, 0.15, 0),
    ] {
        recognizer.observe(&start, time);
        let end = start.map(|finger| Contact {
            x: finger.x + dx,
            y: finger.y + dy,
            ..finger
        });
        recognizer.observe(&end, time + 0.18);
        assert_eq!(recognizer.observe(&[], time + 0.21) as u32, expected);
    }
}

#[test]
fn configured_three_finger_tap_rejects_rollovers_and_coexists_with_tip_taps() {
    let mut recognizer = Recognizer::default();
    recognizer.extra.mask = (1 << 5) | (1 << 19);
    let three = [ANCHOR, LEFT, RIGHT];
    recognizer.observe(&three[..2], 1.0);
    recognizer.observe(&three, 1.02);
    recognizer.observe(&three[1..], 1.09);
    assert_eq!(recognizer.observe(&[], 1.10) as u32, 5);
    recognizer.observe(&[ANCHOR], 2.0);
    recognizer.observe(&[ANCHOR, LEFT], 2.08);
    assert_eq!(recognizer.observe(&[ANCHOR], 2.15), TipLeft);
    assert_eq!(recognizer.observe(&[], 2.17), None);
    recognizer.observe(&three[..2], 3.0);
    recognizer.observe(&three[1..], 3.03);
    assert_eq!(recognizer.observe(&[], 3.09), None);
}
