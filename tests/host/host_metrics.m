#import "host_metrics.h"

#import <libproc.h>
#import <mach/mach.h>
#import <mach/mach_time.h>
#import <objc/runtime.h>
#import <sys/resource.h>

static double MachToSeconds(uint64_t value) {
  static mach_timebase_info_data_t timebase;
  if (timebase.denom == 0) {
    mach_timebase_info(&timebase);
  }
  return (double)value * timebase.numer / timebase.denom / 1e9;
}

static BOOL RusageFor(pid_t pid, struct rusage_info_v4* info) {
  return proc_pid_rusage(pid, RUSAGE_INFO_V4, (rusage_info_t*)info) == 0;
}

HostProcessSample HostSampleProcesses(void) {
  HostProcessSample sample = {0};
  sample.time = NSProcessInfo.processInfo.systemUptime;
  pid_t self = getpid();
  struct rusage_info_v4 info;
  if (RusageFor(self, &info)) {
    sample.cpuSeconds = MachToSeconds(info.ri_user_time + info.ri_system_time);
    sample.wakeups = info.ri_interrupt_wkups + info.ri_pkg_idle_wkups;
    sample.footprint = info.ri_phys_footprint;
    sample.residentSize = info.ri_resident_size;
  }
  struct proc_taskinfo task;
  if (proc_pidinfo(self, PROC_PIDTASKINFO, 0, &task, sizeof(task)) ==
      sizeof(task)) {
    sample.threads = task.pti_threadnum;
  }
  mach_port_name_array_t names = NULL;
  mach_msg_type_number_t nameCount = 0;
  mach_port_type_array_t types = NULL;
  mach_msg_type_number_t typeCount = 0;
  if (mach_port_names(mach_task_self(), &names, &nameCount, &types,
                      &typeCount) == KERN_SUCCESS) {
    sample.ports = (int)nameCount;
    vm_deallocate(mach_task_self(), (vm_address_t)names,
                  nameCount * sizeof(*names));
    vm_deallocate(mach_task_self(), (vm_address_t)types,
                  typeCount * sizeof(*types));
  }
  int fdBytes = proc_pidinfo(self, PROC_PIDLISTFDS, 0, NULL, 0);
  if (fdBytes > 0) {
    struct proc_fdinfo* fds = malloc(fdBytes);
    int used = proc_pidinfo(self, PROC_PIDLISTFDS, 0, fds, fdBytes);
    sample.fds = used > 0 ? used / (int)sizeof(struct proc_fdinfo) : 0;
    free(fds);
  }
  pid_t children[1024];
  int bytes = proc_listpids(PROC_PPID_ONLY, (uint32_t)self, children,
                            sizeof(children));
  int count = bytes > 0 ? bytes / (int)sizeof(pid_t) : 0;
  for (int i = 0; i < count; i++) {
    if (children[i] <= 0) {
      continue;
    }
    char name[2 * MAXCOMLEN + 1] = {0};
    proc_name(children[i], name, sizeof(name));
    if (!strstr(name, "Helper")) {
      continue;
    }
    if (!RusageFor(children[i], &info)) {
      continue;
    }
    sample.helpers++;
    sample.helperCpuSeconds +=
        MachToSeconds(info.ri_user_time + info.ri_system_time);
    sample.helperWakeups += info.ri_interrupt_wkups + info.ri_pkg_idle_wkups;
    sample.helperFootprint += info.ri_phys_footprint;
  }
  return sample;
}

NSDictionary<NSNumber*, NSNumber*>* HostRendererCPU(void) {
  NSMutableDictionary* result = [NSMutableDictionary dictionary];
  pid_t children[1024];
  int bytes = proc_listpids(PROC_PPID_ONLY, (uint32_t)getpid(), children,
                            sizeof(children));
  int count = bytes > 0 ? bytes / (int)sizeof(pid_t) : 0;
  for (int i = 0; i < count; i++) {
    char path[PROC_PIDPATHINFO_MAXSIZE] = {0};
    struct rusage_info_v4 info;
    if (children[i] > 0 && proc_pidpath(children[i], path, sizeof(path)) > 0 &&
        strstr(path, "(Renderer)") && RusageFor(children[i], &info)) {
      result[@(children[i])] =
          @(MachToSeconds(info.ri_user_time + info.ri_system_time));
    }
  }
  return result;
}

NSString* HostDescribeSample(HostProcessSample s) {
  return [NSString
      stringWithFormat:@"footprint %.1f MB, resident %.1f MB, threads %d, "
                       @"ports %d, fds %d, helpers %d (%.1f MB)",
                       s.footprint / 1048576.0, s.residentSize / 1048576.0,
                       s.threads, s.ports, s.fds, s.helpers,
                       s.helperFootprint / 1048576.0];
}

@implementation HostStallWatch {
  dispatch_source_t _timer;
  double _interval;
}

- (void)startWithInterval:(double)interval {
  [self stop];
  _interval = interval;
  _timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0,
                                  dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
  dispatch_source_set_timer(_timer, dispatch_time(DISPATCH_TIME_NOW, 0),
                            (uint64_t)(interval * NSEC_PER_SEC),
                            (uint64_t)(interval * NSEC_PER_SEC / 10));
  __weak HostStallWatch* weakSelf = self;
  dispatch_source_set_event_handler(_timer, ^{
    double posted = NSProcessInfo.processInfo.systemUptime;
    dispatch_async(dispatch_get_main_queue(), ^{
      HostStallWatch* strongSelf = weakSelf;
      if (!strongSelf) {
        return;
      }
      double latency = NSProcessInfo.processInfo.systemUptime - posted;
      strongSelf->_pings++;
      if (latency > strongSelf->_maxStall) {
        strongSelf->_maxStall = latency;
      }
    });
  });
  dispatch_resume(_timer);
}

- (void)stop {
  if (_timer) {
    dispatch_source_cancel(_timer);
    _timer = nil;
  }
}

- (void)reset {
  _maxStall = 0;
  _pings = 0;
}

- (void)dealloc {
  [self stop];
}

@end

@implementation HostCallbackCounter {
  NSArray<Protocol*>* _protocols;
  NSMutableDictionary<NSString*, NSNumber*>* _counts;
}

- (instancetype)initWithProtocols:(NSArray<Protocol*>*)protocols {
  self = [super init];
  _protocols = protocols;
  _counts = [NSMutableDictionary dictionary];
  return self;
}

- (const char*)typesFor:(SEL)selector {
  for (Protocol* protocol in _protocols) {
    for (int required = 1; required >= 0; required--) {
      struct objc_method_description d =
          protocol_getMethodDescription(protocol, selector, required, YES);
      if (d.types) {
        return d.types;
      }
    }
  }
  return NULL;
}

- (BOOL)respondsToSelector:(SEL)selector {
  if ([super respondsToSelector:selector]) {
    return YES;
  }
  const char* types = [self typesFor:selector];
  return types && types[0] == 'v';
}

- (BOOL)conformsToProtocol:(Protocol*)protocol {
  return [_protocols containsObject:protocol] ||
         [super conformsToProtocol:protocol];
}

- (NSMethodSignature*)methodSignatureForSelector:(SEL)selector {
  NSMethodSignature* own = [super methodSignatureForSelector:selector];
  if (own) {
    return own;
  }
  const char* types = [self typesFor:selector];
  return [NSMethodSignature
      signatureWithObjCTypes:types ? types : "v@:"];
}

- (void)forwardInvocation:(NSInvocation*)invocation {
  NSString* name = NSStringFromSelector(invocation.selector);
  _counts[name] = @(_counts[name].unsignedIntegerValue + 1);
}

- (NSUInteger)total {
  NSUInteger total = 0;
  for (NSNumber* n in _counts.allValues) {
    total += n.unsignedIntegerValue;
  }
  return total;
}

- (NSDictionary<NSString*, NSNumber*>*)snapshot {
  return [_counts copy];
}

- (NSDictionary<NSString*, NSNumber*>*)countsSince:
    (NSDictionary<NSString*, NSNumber*>*)baseline {
  NSMutableDictionary* delta = [NSMutableDictionary dictionary];
  [_counts enumerateKeysAndObjectsUsingBlock:^(NSString* key, NSNumber* value,
                                               BOOL* stop) {
    NSUInteger d = value.unsignedIntegerValue - baseline[key].unsignedIntegerValue;
    if (d) {
      delta[key] = @(d);
    }
  }];
  return delta;
}

@end

static void StopChildTasks(void) {
  pid_t children[1024];
  int bytes = proc_listpids(PROC_PPID_ONLY, (uint32_t)getpid(), children,
                            sizeof(children));
  int count = bytes > 0 ? bytes / (int)sizeof(pid_t) : 0;
  for (int i = 0; i < count; i++) {
    char name[2 * MAXCOMLEN + 1] = {0};
    if (children[i] > 0 && proc_name(children[i], name, sizeof(name)) > 0 &&
        !strstr(name, "Helper") && !strstr(name, "crashpad")) {
      kill(children[i], SIGTERM);
    }
  }
}

__attribute__((constructor)) static void RegisterStopChildTasks(void) {
  atexit(StopChildTasks);
}
