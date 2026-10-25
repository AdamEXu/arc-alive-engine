// Process measurements for the idle and soak scenarios: CPU time, wakeups,
// footprint and handle counts of the host (the browser process) and its
// Chromium helpers, a main-thread stall watch and a delegate proxy that counts
// the engine's callbacks.

#import <Foundation/Foundation.h>

typedef struct {
  double time;
  double cpuSeconds;
  uint64_t wakeups;
  uint64_t footprint;
  uint64_t residentSize;
  int threads;
  int ports;
  int fds;
  int helpers;
  double helperCpuSeconds;
  uint64_t helperWakeups;
  uint64_t helperFootprint;
} HostProcessSample;

HostProcessSample HostSampleProcesses(void);
// CPU seconds of every renderer helper, keyed by pid.
NSDictionary<NSNumber*, NSNumber*>* HostRendererCPU(void);
NSString* HostDescribeSample(HostProcessSample sample);

@interface HostStallWatch : NSObject
@property(nonatomic, readonly) double maxStall;
@property(nonatomic, readonly) NSUInteger pings;
- (void)startWithInterval:(double)interval;
- (void)stop;
- (void)reset;
@end

// Answers every void method of the given protocols and counts the calls.
@interface HostCallbackCounter : NSObject
- (instancetype)initWithProtocols:(NSArray<Protocol*>*)protocols;
- (NSUInteger)total;
- (NSDictionary<NSString*, NSNumber*>*)countsSince:
    (NSDictionary<NSString*, NSNumber*>*)baseline;
- (NSDictionary<NSString*, NSNumber*>*)snapshot;
@end
