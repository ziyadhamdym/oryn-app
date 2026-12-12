#[derive(Default)]
pub struct OrynCaptureClock {
    pause_start: Option<i64>,
    resume_floor: Option<i64>,
    excluded_duration: i64,
    first_video: Option<i64>,
    last_by_track: [Option<i64>; 3],
}

#[derive(Clone, Copy)]
#[repr(u8)]
enum Track {
    Video,
    SystemAudio,
    Microphone,
}

impl TryFrom<u8> for Track {
    type Error = ();

    fn try_from(value: u8) -> Result<Self, Self::Error> {
        match value {
            0 => Ok(Self::Video),
            1 => Ok(Self::SystemAudio),
            2 => Ok(Self::Microphone),
            _ => Err(()),
        }
    }
}

impl OrynCaptureClock {
    fn pause(&mut self, time: i64) -> bool {
        if time < self.resume_floor.unwrap_or(0) || self.pause_start.is_some() {
            return false;
        }
        self.pause_start = Some(time);
        true
    }

    fn resume(&mut self, time: i64) -> bool {
        let Some(start) = self.pause_start else {
            return false;
        };
        if time < start {
            return false;
        }

        // A pause before there is any media should not shift the writer's time origin.
        if self.first_video.is_some() {
            let Some(total) = self.excluded_duration.checked_add(time - start) else {
                return false;
            };
            self.excluded_duration = total;
        }
        self.pause_start = None;
        self.resume_floor = Some(time);
        true
    }

    fn map(&mut self, track: Track, time: i64) -> Option<i64> {
        if time < self.resume_floor.unwrap_or(0) || self.pause_start.is_some() {
            return None;
        }
        if self.first_video.is_none() && !matches!(track, Track::Video) {
            return None;
        }

        let adjusted = time.checked_sub(self.excluded_duration)?;
        // Tracks share the writer's first video timestamp but arrive independently.
        if adjusted < self.first_video.unwrap_or(0) {
            return None;
        }
        let last = &mut self.last_by_track[track as usize];
        if last.is_some_and(|previous| adjusted <= previous) {
            return None;
        }

        self.first_video.get_or_insert(adjusted);
        *last = Some(adjusted);
        Some(adjusted)
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn oryn_capture_clock_create() -> *mut OrynCaptureClock {
    Box::into_raw(Box::new(OrynCaptureClock::default()))
}

/// # Safety
/// A non-null pointer must come from create and be destroyed exactly once.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn oryn_capture_clock_destroy(clock: *mut OrynCaptureClock) {
    if !clock.is_null() {
        // SAFETY: the caller transfers back the allocation created by Box::into_raw.
        drop(unsafe { Box::from_raw(clock) });
    }
}

/// # Safety
/// A non-null clock pointer must be live and exclusively accessible for this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn oryn_capture_clock_pause(clock: *mut OrynCaptureClock, time: i64) -> bool {
    // SAFETY: the caller guarantees exclusive access to a live clock.
    unsafe { clock.as_mut() }.is_some_and(|clock| clock.pause(time))
}

/// # Safety
/// A non-null clock pointer must be live and exclusively accessible for this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn oryn_capture_clock_resume(
    clock: *mut OrynCaptureClock,
    time: i64,
) -> bool {
    // SAFETY: the caller guarantees exclusive access to a live clock.
    unsafe { clock.as_mut() }.is_some_and(|clock| clock.resume(time))
}

/// # Safety
/// A non-null clock pointer must be live and exclusively accessible for this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn oryn_capture_clock_map(
    clock: *mut OrynCaptureClock,
    track: u8,
    time: i64,
) -> i64 {
    let Ok(track) = Track::try_from(track) else {
        return -1;
    };
    // SAFETY: the caller guarantees exclusive access to a live clock.
    unsafe { clock.as_mut() }
        .and_then(|clock| clock.map(track, time))
        .unwrap_or(-1)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn repeated_pauses_apply_one_offset_to_all_tracks() {
        let mut clock = OrynCaptureClock::default();
        assert_eq!(clock.map(Track::Video, 100), Some(100));
        assert_eq!(clock.map(Track::SystemAudio, 104), Some(104));
        assert_eq!(clock.map(Track::Microphone, 105), Some(105));

        assert!(clock.pause(110));
        assert!(!clock.pause(115));
        assert_eq!(clock.map(Track::Video, 140), None);
        assert_eq!(clock.map(Track::SystemAudio, 150), None);
        assert_eq!(clock.map(Track::Microphone, 150), None);
        assert!(!clock.resume(109));
        assert!(clock.resume(210));
        assert!(!clock.resume(211));

        assert_eq!(clock.map(Track::SystemAudio, 209), None);
        assert_eq!(clock.map(Track::Video, 214), Some(114));
        assert_eq!(clock.map(Track::SystemAudio, 218), Some(118));
        assert_eq!(clock.map(Track::Microphone, 219), Some(119));

        assert!(clock.pause(225));
        assert!(clock.resume(325));
        assert!(clock.pause(330));
        assert!(clock.resume(530));
        assert_eq!(clock.map(Track::Microphone, 529), None);
        assert_eq!(clock.map(Track::Video, 540), Some(140));
        assert_eq!(clock.map(Track::SystemAudio, 546), Some(146));
        assert_eq!(clock.map(Track::Microphone, 548), Some(148));
    }

    #[test]
    fn pause_before_first_video_does_not_move_the_origin() {
        let mut clock = OrynCaptureClock::default();
        assert!(clock.pause(10));
        assert!(clock.resume(30));
        assert_eq!(clock.map(Track::Video, 29), None);
        assert_eq!(clock.map(Track::Microphone, 32), None);
        assert_eq!(clock.map(Track::Video, 35), Some(35));
        assert_eq!(clock.map(Track::SystemAudio, 34), None);
        assert_eq!(clock.map(Track::Microphone, 35), Some(35));
        assert_eq!(clock.map(Track::SystemAudio, 36), Some(36));
    }

    #[test]
    fn a_track_rejects_its_own_duplicate_and_backwards_samples() {
        let mut clock = OrynCaptureClock::default();
        assert_eq!(clock.map(Track::Video, -1), None);
        assert_eq!(clock.map(Track::Video, 100), Some(100));
        assert_eq!(clock.map(Track::SystemAudio, 108), Some(108));
        assert_eq!(clock.map(Track::SystemAudio, 107), None);
        assert_eq!(clock.map(Track::SystemAudio, 108), None);
        assert_eq!(clock.map(Track::Microphone, 108), Some(108));
        assert_eq!(clock.map(Track::Video, 106), Some(106));
        assert_eq!(clock.map(Track::Video, i64::MAX), Some(i64::MAX));
    }
}
