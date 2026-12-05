#import <Preferences/PSListController.h>
#import <Preferences/PSSpecifier.h>
#import <spawn.h>

@interface DinaLockPrefsListController : PSListController
@end

@implementation DinaLockPrefsListController

- (id)specifiers {
	if (!_specifiers) {
		_specifiers = [self loadSpecifiersFromPlistName:@"Root" target:self];
	}
	return _specifiers;
}

- (void)respring {
	// killall лежит в разных местах на rootful (/usr/bin) и rootless (/var/jb/usr/bin),
	// поэтому перебираем варианты. sbreload — запасной путь.
	const char *killalls[] = {
		"/var/jb/usr/bin/killall",
		"/usr/bin/killall",
		NULL
	};
	for (int i = 0; killalls[i]; i++) {
		pid_t pid;
		const char *args[] = { killalls[i], "SpringBoard", NULL };
		if (posix_spawn(&pid, killalls[i], NULL, NULL, (char *const *)args, NULL) == 0) return;
	}
}

@end
