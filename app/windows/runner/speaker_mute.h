#ifndef RUNNER_SPEAKER_MUTE_H_
#define RUNNER_SPEAKER_MUTE_H_

// "Sound only on the TV": mutes the PC's default speakers while a share is
// running and puts back the user's own mute state afterwards. Screen-share
// audio is captured per application (process loopback), before the speaker
// mute is applied.
namespace speaker_mute {

// mute=true mutes the default playback device (remembering its old state);
// mute=false restores that state. Returns false if no device is available.
bool SetMuted(bool mute);

// Restores the speakers if SpanCast muted them (safe to call any time).
void Restore();

// Unmutes if a previous SpanCast run crashed while it had muted the speakers.
void RecoverAfterCrash();

}  // namespace speaker_mute

#endif  // RUNNER_SPEAKER_MUTE_H_
