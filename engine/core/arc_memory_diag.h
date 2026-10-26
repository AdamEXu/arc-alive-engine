#ifndef ARC_CORE_ARC_MEMORY_DIAG_H_
#define ARC_CORE_ARC_MEMORY_DIAG_H_

namespace arc {

// With --arc-alive-allocator-dumps=<seconds>, logs the browser process's
// largest memory-infra allocator dumps periodically (test investigations).
void StartAllocatorDumpLogging();

}  // namespace arc

#endif  // ARC_CORE_ARC_MEMORY_DIAG_H_
