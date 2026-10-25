// Password save prompt: a login form submitted on a web origin reaches the
// UI delegate as webContents:didSubmitCredentials: (spec: "Autofill and
// password saving"). Chrome's password manager ignores file:// (not a web
// scheme) and opaque data: origins, so the form from pages/ef_login.html is
// put into https://example.com, and the fields are typed through the DevTools
// protocol (trusted input, as from the keyboard).

#import "host.h"

@interface PasswordsProbe : NSObject
@property(nonatomic, strong) ArcLoginCredentialsSaveRequest* request;
@property(nonatomic) NSUInteger requests;
@end

@implementation PasswordsProbe

- (void)webContents:(ArcWebContents*)webContents
    didSubmitCredentials:(ArcLoginCredentialsSaveRequest*)submitCredentials {
  HostLog(@"<- didSubmitCredentials: isUpdate %d", submitCredentials.isUpdate);
  _request = submitCredentials;
  _requests++;
}

@end

@interface PasswordsCommand : NSObject <ArcDevToolsProtocolCommand>
@property(nonatomic, strong) NSString* domain;
@property(nonatomic, strong) NSString* name;
@property(nonatomic, strong) NSString* params;
@end

@implementation PasswordsCommand
@end

static PasswordsProbe* g_passwordsProbe;
static ArcWebContents* g_passwordsTab;

static NSString* PagesDir(void) {
  NSString* dir = HostOption(@"host-pages-dir", nil);
  if (dir) {
    return dir;
  }
  // out/host/ArcAliveTestHost.app/Contents/MacOS/ArcAliveTestHost
  NSString* path = NSProcessInfo.processInfo.arguments.firstObject;
  for (int i = 0; i < 6; ++i) {
    path = [path stringByDeletingLastPathComponent];
  }
  return [path stringByAppendingPathComponent:@"tests/host/pages"];
}

static NSString* JSONString(id object) {
  NSData* data = [NSJSONSerialization dataWithJSONObject:object
                                                 options:NSJSONWritingFragmentsAllowed
                                                   error:nil];
  return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
}

static void Send(NSString* domain, NSString* name, NSDictionary* params,
                 dispatch_block_t then) {
  PasswordsCommand* command = [[PasswordsCommand alloc] init];
  command.domain = domain;
  command.name = name;
  command.params = JSONString(params);
  NSError* error = nil;
  BOOL sent = [g_passwordsTab.devTools execute:command
                                    completion:^(NSString* json, NSError* failure) {
                                      if (failure) {
                                        HostLog(@"%@.%@ failed: %@", domain, name,
                                                failure.localizedDescription);
                                      }
                                      then();
                                    }
                                         error:&error];
  if (!sent) {
    HostLog(@"%@.%@ not sent: %@", domain, name, error);
    then();
  }
}

static void Evaluate(NSString* expression, dispatch_block_t then) {
  Send(@"Runtime", @"evaluate",
       @{@"expression" : expression, @"userGesture" : @YES}, then);
}

static void TypeInto(NSString* elementId, NSString* text, dispatch_block_t then) {
  Evaluate([NSString stringWithFormat:@"document.getElementById(%@).focus(); 0",
                                      JSONString(elementId)],
           ^{
             Send(@"Input", @"insertText", @{@"text" : text}, then);
           });
}

static void Finish(dispatch_block_t done) {
  [g_passwordsTab.nativeView removeFromSuperview];
  [g_passwordsTab close];
  g_passwordsTab = nil;
  done();
}

static void SubmitForm(dispatch_block_t done) {
  NSString* username = [NSString
      stringWithFormat:@"ef-user-%lld",
                       (long long)NSDate.date.timeIntervalSince1970];
  TypeInto(@"ef-username", username, ^{
    TypeInto(@"ef-password", @"ef-Secret-4821!", ^{
      Evaluate(@"document.getElementById('ef-login').requestSubmit(); 0", ^{
        HostWaitUntil(
            15,
            ^BOOL {
              return g_passwordsProbe.request != nil;
            },
            ^(BOOL asked) {
              HostExpect(asked,
                         @"form submission sends didSubmitCredentials: (url %@)",
                         g_passwordsTab.url);
              ArcLoginCredentialsSaveRequest* request = g_passwordsProbe.request;
              HostExpect(asked && !request.isUpdate,
                         @"a new username is a save, not an update");
              HostExpect(g_passwordsProbe.requests == 1,
                         @"one request per submission (%lu)",
                         (unsigned long)g_passwordsProbe.requests);
              [request save];
              [request cancel];
              HostExpect(YES, @"save, then a late cancel, return");
              Finish(done);
            });
      });
    });
  });
}

HOST_SCENARIO(passwords) {
  g_passwordsProbe = [[PasswordsProbe alloc] init];
  NSString* page =
      [NSString stringWithContentsOfFile:[PagesDir()
                                             stringByAppendingPathComponent:
                                                 @"ef_login.html"]
                                encoding:NSUTF8StringEncoding
                                   error:nil];
  NSRange start = [page rangeOfString:@"<body>"];
  NSRange end = [page rangeOfString:@"</body>"];
  HostExpect(start.location != NSNotFound && end.location != NSNotFound,
             @"pages/ef_login.html readable (%@)", PagesDir());
  if (start.location == NSNotFound || end.location == NSNotFound) {
    done();
    return;
  }
  NSString* body = [page
      substringWithRange:NSMakeRange(NSMaxRange(start),
                                     end.location - NSMaxRange(start))];
  g_passwordsTab =
      [host.browser createWebContents:[[ArcWebContentsConfiguration alloc] init]];
  [g_passwordsTab setUIDelegate:(id<ArcWebContentsUIDelegate>)g_passwordsProbe];
  NSView* view = g_passwordsTab.nativeView;
  view.frame = NSMakeRect(0, 0, 400, 300);
  [host.window.contentView addSubview:view];
  [g_passwordsTab.navigationController
                 load:[NSURL URLWithString:@"https://example.com/?ef-login"]
      initiatorOrigin:nil];
  HostWaitUntil(
      15,
      ^BOOL {
        return !g_passwordsTab.isLoading &&
               [g_passwordsTab.title isEqualToString:@"Example Domain"];
      },
      ^(BOOL loaded) {
        HostExpect(loaded, @"login tab loaded");
        Evaluate([NSString stringWithFormat:@"document.body.innerHTML = %@; "
                                            @"document.title = 'ef login'; 0",
                                            JSONString(body)],
                 ^{
                   // Give the password manager time to parse the new form.
                   HostAfter(1.0, ^{
                     SubmitForm(done);
                   });
                 });
      });
}
