// Codesaver.saver — the macOS screen saver for codesaver.
//
// Shows codesaver's page (../index.html) in a WKWebView and serves everything it
// asks for in-process through a codesaver:// URL scheme handler: the page, the
// vendored highlight.js assets, the file list and the file contents. No server, no
// port, no login item. macOS runs third-party savers inside legacyScreenSaver, whose
// sandbox allows read-only access to the whole disk except TCC-protected folders
// (~/Documents, ~/Desktop, ~/Downloads, iCloud Drive), so the folder is read directly.
//
// Folder: first line of ~/.config/codesaver/folder (`codesaver folder <path>`),
// else ~/code. Which files are shown comes from filters.json, shared with server.py.
//
// Built and installed per machine by saver/build.sh (via `codesaver install`).

#import <ScreenSaver/ScreenSaver.h>
#import <WebKit/WebKit.h>
#include <pwd.h>
#include <unistd.h>

// legacyScreenSaver points NSHomeDirectory() at its sandbox container; config and
// the default folder live in the real home.
static NSString *WEDRealHome(void) {
  struct passwd *pw = getpwuid(getuid());
  return (pw && pw->pw_dir) ? @(pw->pw_dir) : NSHomeDirectory();
}

static NSString *WEDConfiguredRoot(void) {
  NSString *home = WEDRealHome();
  NSString *cfg = [home stringByAppendingPathComponent:@".config/codesaver/folder"];
  NSString *text = [NSString stringWithContentsOfFile:cfg encoding:NSUTF8StringEncoding error:nil];
  NSString *line = [[text componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet].firstObject
      stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
  if (line.length == 0) return [home stringByAppendingPathComponent:@"code"];
  if ([line isEqualToString:@"~"]) return home;
  if ([line hasPrefix:@"~/"]) return [home stringByAppendingPathComponent:[line substringFromIndex:2]];
  return line;
}

#pragma mark - codesaver:// scheme handler

@interface WEDCodesaverSchemeHandler : NSObject <WKURLSchemeHandler>
- (instancetype)initWithRoot:(NSString *)root bundle:(NSBundle *)bundle;
@end

@implementation WEDCodesaverSchemeHandler {
  NSString *_root;            // standardized folder being shown
  NSBundle *_bundle;
  NSDictionary *_filters;
  NSArray<NSString *> *_files;  // listed once per session, on _queue
  dispatch_queue_t _queue;    // file system work stays off the main thread
  NSHashTable *_live;         // tasks WebKit hasn't stopped; main thread only
}

- (instancetype)initWithRoot:(NSString *)root bundle:(NSBundle *)bundle {
  if ((self = [super init])) {
    _root = root.stringByStandardizingPath;
    _bundle = bundle;
    NSData *json = [NSData dataWithContentsOfURL:[bundle URLForResource:@"filters" withExtension:@"json"]];
    _filters = json ? [NSJSONSerialization JSONObjectWithData:json options:0 error:nil] : nil;
    _queue = dispatch_queue_create("com.wedops.codesaver.fs", DISPATCH_QUEUE_SERIAL);
    _live = [NSHashTable hashTableWithOptions:NSPointerFunctionsObjectPointerPersonality];
  }
  return self;
}

// Mirrors collect_files() in server.py.
- (NSArray<NSString *> *)collectFiles {
  NSSet *exts = [NSSet setWithArray:_filters[@"code_ext"] ?: @[]];
  NSSet *skip = [NSSet setWithArray:_filters[@"skip_dirs"] ?: @[]];
  unsigned long long maxBytes = [_filters[@"max_bytes"] unsignedLongLongValue] ?: 200000;
  NSMutableArray<NSString *> *out = [NSMutableArray array];
  NSDirectoryEnumerator<NSString *> *en = [NSFileManager.defaultManager enumeratorAtPath:_root];
  for (NSString *rel in en) {
    NSDictionary *attrs = en.fileAttributes;
    NSString *name = rel.lastPathComponent;
    if ([attrs.fileType isEqualToString:NSFileTypeDirectory]) {
      if ([skip containsObject:name] || [name hasPrefix:@"."]) [en skipDescendants];
      continue;
    }
    if (![attrs.fileType isEqualToString:NSFileTypeRegular]) continue;
    NSString *ext = rel.pathExtension.lowercaseString;
    if (ext.length == 0 || ![exts containsObject:[@"." stringByAppendingString:ext]]) continue;
    if ([name containsString:@".min."]) continue;
    unsigned long long size = attrs.fileSize;
    if (size == 0 || size > maxBytes) continue;
    [out addObject:rel];
  }
  [out sortUsingSelector:@selector(compare:)];
  return out;
}

// `rel` resolved under `base`, or nil if it escapes it.
static NSString *WEDContained(NSString *base, NSString *rel) {
  NSString *full = [base stringByAppendingPathComponent:rel].stringByStandardizingPath;
  return [full hasPrefix:[base stringByAppendingString:@"/"]] ? full : nil;
}

- (void)webView:(WKWebView *)webView startURLSchemeTask:(id<WKURLSchemeTask>)task {
  [_live addObject:task];
  NSURLComponents *url = [NSURLComponents componentsWithURL:task.request.URL resolvingAgainstBaseURL:NO];
  NSString *path = url.path.length ? url.path : @"/";
  NSString *res = _bundle.resourcePath;

  if ([path isEqualToString:@"/"] || [path isEqualToString:@"/index.html"]) {
    NSData *d = [NSData dataWithContentsOfFile:[res stringByAppendingPathComponent:@"index.html"]];
    [self finish:task status:d ? 200 : 404 type:@"text/html; charset=utf-8" data:d];
  } else if ([path hasPrefix:@"/vendor/"]) {
    NSString *vendor = [res stringByAppendingPathComponent:@"vendor"];
    NSString *full = WEDContained(vendor, [path substringFromIndex:@"/vendor/".length]);
    NSData *d = full ? [NSData dataWithContentsOfFile:full] : nil;
    NSString *type = [full hasSuffix:@".css"] ? @"text/css; charset=utf-8"
                   : [full hasSuffix:@".js"] ? @"application/javascript; charset=utf-8"
                   : @"application/octet-stream";
    [self finish:task status:d ? 200 : 404 type:type data:d];
  } else if ([path isEqualToString:@"/api/files"]) {
    dispatch_async(_queue, ^{
      if (!self->_files) self->_files = [self collectFiles];
      NSData *d = [NSJSONSerialization dataWithJSONObject:self->_files options:0 error:nil];
      [self finish:task status:200 type:@"application/json" data:d];
    });
  } else if ([path isEqualToString:@"/file"]) {
    NSString *rel = nil;
    for (NSURLQueryItem *q in url.queryItems) if ([q.name isEqualToString:@"path"]) rel = q.value;
    NSString *full = rel.length ? WEDContained(_root, rel) : nil;
    dispatch_async(_queue, ^{
      // Raw bytes: the page decodes as UTF-8 with replacement, like server.py's errors="replace".
      NSData *d = full ? [NSData dataWithContentsOfFile:full] : nil;
      [self finish:task status:d ? 200 : (full ? 404 : 403) type:@"text/plain; charset=utf-8" data:d];
    });
  } else {
    [self finish:task status:404 type:@"text/plain; charset=utf-8" data:nil];
  }
}

- (void)webView:(WKWebView *)webView stopURLSchemeTask:(id<WKURLSchemeTask>)task {
  [_live removeObject:task];
}

- (void)finish:(id<WKURLSchemeTask>)task status:(NSInteger)status type:(NSString *)type data:(NSData *)data {
  data = data ?: [NSData data];
  dispatch_async(dispatch_get_main_queue(), ^{
    // Messaging a task WebKit already stopped raises — and would take down the saver host.
    if (![self->_live containsObject:task]) return;
    [self->_live removeObject:task];
    NSHTTPURLResponse *resp = [[NSHTTPURLResponse alloc]
        initWithURL:task.request.URL statusCode:status HTTPVersion:@"HTTP/1.1"
        headerFields:@{@"Content-Type": type,
                       @"Content-Length": [NSString stringWithFormat:@"%lu", (unsigned long)data.length],
                       @"Cache-Control": @"no-store"}];
    @try {
      [task didReceiveResponse:resp];
      [task didReceiveData:data];
      [task didFinish];
    } @catch (NSException *e) {
      NSLog(@"codesaver: dropped response for %@: %@", task.request.URL.path, e.reason);
    }
  });
}

@end

#pragma mark - web view that leaves input to the screen saver engine

// Private WKWebView switch (WebKit's WKWebViewPrivate.h). legacyScreenSaver draws
// into a window macOS reports as occluded, so WebKit treats the page as hidden: it
// freezes CSS transitions (the code's fade-in never leaves opacity 0, leaving only
// the file name on screen) and throttles timers. Turning occlusion detection off
// keeps the page visible.
@interface WKWebView (WEDPrivate)
- (void)_setWindowOcclusionDetectionEnabled:(BOOL)enabled;
@end

@interface WEDPassiveWebView : WKWebView
@end

@implementation WEDPassiveWebView
- (NSView *)hitTest:(NSPoint)point { return nil; }
- (BOOL)acceptsFirstResponder { return NO; }
@end

#pragma mark - the screen saver view

@interface WEDCodesaverView : ScreenSaverView
@end

@implementation WEDCodesaverView {
  WKWebView *_web;
  WEDCodesaverSchemeHandler *_handler;
}

- (instancetype)initWithFrame:(NSRect)frame isPreview:(BOOL)isPreview {
  if ((self = [super initWithFrame:frame isPreview:isPreview])) {
    self.animationTimeInterval = 1.0;  // the page animates itself; nothing to draw per frame
    self.wantsLayer = YES;
    self.layer.backgroundColor = NSColor.blackColor.CGColor;
    // Since Sonoma, legacyScreenSaver doesn't reliably call -stopAnimation or release
    // views when the saver ends; without this the page keeps paging in the background.
    [NSDistributedNotificationCenter.defaultCenter addObserver:self selector:@selector(saverWillStop:)
                                                          name:@"com.apple.screensaver.willstop" object:nil];
  }
  return self;
}

- (void)dealloc {
  [NSDistributedNotificationCenter.defaultCenter removeObserver:self];
}

- (void)startAnimation {
  [super startAnimation];
  [self loadPage];
}

- (void)stopAnimation {
  [super stopAnimation];
  [self unloadPage];
}

- (void)saverWillStop:(NSNotification *)note {
  if (!self.isPreview) [self unloadPage];
}

- (void)loadPage {
  if (_web) return;
  NSString *root = WEDConfiguredRoot();
  _handler = [[WEDCodesaverSchemeHandler alloc] initWithRoot:root bundle:[NSBundle bundleForClass:self.class]];
  WKWebViewConfiguration *cfg = [WKWebViewConfiguration new];
  [cfg setURLSchemeHandler:_handler forURLScheme:@"codesaver"];
  _web = [[WEDPassiveWebView alloc] initWithFrame:self.bounds configuration:cfg];
  _web.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  @try { [_web setValue:@NO forKey:@"drawsBackground"]; } @catch (NSException *e) {}  // no white flash
  if ([_web respondsToSelector:@selector(_setWindowOcclusionDetectionEnabled:)]) {
    [_web _setWindowOcclusionDetectionEnabled:NO];
  }
  [self addSubview:_web];
  NSString *page = self.isPreview ? @"codesaver://app/?saver=1&preview=1" : @"codesaver://app/?saver=1";
  [_web loadRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:page]]];
  NSLog(@"codesaver: showing %@%@", root, self.isPreview ? @" (preview)" : @"");
}

- (void)unloadPage {
  if (!_web) return;
  [_web stopLoading];
  [_web removeFromSuperview];
  _web = nil;
  _handler = nil;
}

- (void)animateOneFrame {}
- (BOOL)hasConfigureSheet { return NO; }
- (NSWindow *)configureSheet { return nil; }

@end
