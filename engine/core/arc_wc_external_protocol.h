#ifndef ARC_CORE_ARC_WC_EXTERNAL_PROTOCOL_H_
#define ARC_CORE_ARC_WC_EXTERNAL_PROTOCOL_H_

namespace arc {

// Sends Chromium's external protocol prompts for engine web contents to the
// UI delegate as ArcExternalProtocolDialog (chromium-patches/0020).
// Idempotent.
void InstallExternalProtocolPrompt();

}  // namespace arc

#endif  // ARC_CORE_ARC_WC_EXTERNAL_PROTOCOL_H_
