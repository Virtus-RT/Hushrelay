#ifndef HUSHRELAY_VOICE_PROCESSING_GUARD_H
#define HUSHRELAY_VOICE_PROCESSING_GUARD_H

#include <stdint.h>

/// Runs `body` inside @try/@catch, so an Objective-C exception AVAudioEngine
/// raises for a refused graph or a failed tap becomes an error Swift can fall
/// back from. Answers 0, or 1 with an owned message in `error` (free it with
/// free()).
typedef void (^hushrelay_voice_processing_guard_body)(void);
int32_t hushrelay_voice_processing_guard(hushrelay_voice_processing_guard_body body, char **error);

#endif
