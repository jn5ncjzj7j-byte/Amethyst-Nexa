#import "LauncherPreferences.h"
#import "PLProfiles.h"
#import "utils.h"

static PLProfiles* current;
NSNotificationName const PLProfilesDidChangeNotification = @"PLProfilesDidChange";

static NSString *PLSanitizedProfileFolderName(NSString *name) {
    NSString *folder = [name stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSCharacterSet *invalid = [[NSCharacterSet characterSetWithCharactersInString:@"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-"] invertedSet];
    folder = [[folder componentsSeparatedByCharactersInSet:invalid] componentsJoinedByString:@"_"];
    while ([folder containsString:@"__"]) folder = [folder stringByReplacingOccurrencesOfString:@"__" withString:@"_"];
    folder = [folder stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"_"]];
    return folder.length ? folder : @"instance";
}

static NSString *PLLoaderDirectoryForVersionID(NSString *versionID) {
    NSString *identifier = (versionID ?: @"").lowercaseString;
    if ([identifier hasPrefix:@"fabric-loader-"] || [identifier containsString:@"-fabric-"]) return @"fabric";
    if ([identifier hasPrefix:@"quilt-loader-"] || [identifier containsString:@"-quilt-"]) return @"quilt";
    if ([identifier hasPrefix:@"neoforge-"] || [identifier containsString:@"-neoforge-"]) return @"neoforge";
    if ([identifier hasPrefix:@"forge-"] || [identifier containsString:@"-forge-"]) return @"forge";
    return @"vanilla";
}

@implementation PLProfiles

+ (id)defaultProfiles {
    return @{
        @"profiles": @{
            @"(Default)": @{
                @"name": @"(Default)",
                @"lastVersionId": @"latest-release"
            }
        },
        @"selectedProfile": @"(Default)"
    }.mutableCopy;
}

+ (NSString *)defaultGameDirectoryForProfileName:(NSString *)name versionID:(NSString *)versionID {
    NSString *folder = PLSanitizedProfileFolderName(name);
    NSString *loaderDirectory = PLLoaderDirectoryForVersionID(versionID);
    return [NSString stringWithFormat:@"%@/%@", loaderDirectory, folder];
}

+ (PLProfiles *)current {
    if (!current) {
        [self updateCurrent];
    }
    return current;
}

+ (void)updateCurrent {
    current = [[PLProfiles alloc] initWithCurrentInstance];
    [NSNotificationCenter.defaultCenter postNotificationName:PLProfilesDidChangeNotification object:current];
}

+ (id)profile:(NSMutableDictionary *)profile resolveKey:(id)key {
    if ([key isEqual:@"renderer"]) return @"misg-rendered";
    NSString *value = profile[key];
    if (value.length > 0) {
        return value;
    }

    NSDictionary *valueDefaults = @{
        @"javaVersion": @"0",
        @"gameDir": @"."
    };
    if (valueDefaults[key]) {
        return valueDefaults[key];
    }

    NSDictionary *prefDefaults = @{
        @"defaultTouchCtrl": @"control.default_ctrl",
        @"defaultGamepadCtrl": @"control.default_gamepad_ctrl",
        @"javaArgs": @"java.java_args",
        @"renderer": @"video.renderer"
    };
    return getPrefObject(prefDefaults[key]);
}

+ (id)resolveKeyForCurrentProfile:(id)key {
    return [self profile:self.current.selectedProfile resolveKey:key];
}

- (id)initWithCurrentInstance {
    self = [super init];
    self.profilePath = [@(getenv("GAME_DIR")) stringByAppendingPathComponent:@"launcher_profiles.json"];
    self.profileDict = parseJSONFromFile(self.profilePath);
    if (self.profileDict[@"NSErrorObject"]) {
        self.profileDict = PLProfiles.defaultProfiles;
        [self save];
    }

    NSMutableDictionary *profiles = [self.profileDict[@"profiles"] mutableCopy];
    if (![profiles isKindOfClass:NSMutableDictionary.class]) profiles = [NSMutableDictionary new];
    BOOL migratedGameDirectories = NO;
    NSString *instanceRoot = [NSString stringWithFormat:@"%s/instances/%@", getenv("AME_HOME"), getPrefObject(@"general.game_directory") ?: @"default"];
    NSFileManager *fileManager = NSFileManager.defaultManager;

    for (NSString *key in profiles.allKeys) {
        id rawProfile = profiles[key];
        if (![rawProfile isKindOfClass:NSDictionary.class]) continue;
        NSMutableDictionary *profile = [rawProfile mutableCopy];
        NSString *profileName = [profile[@"name"] isKindOfClass:NSString.class] ? profile[@"name"] : key;
        NSString *versionID = [profile[@"lastVersionId"] isKindOfClass:NSString.class] ? profile[@"lastVersionId"] : @"latest-release";
        NSString *gameDirectory = [profile[@"gameDir"] isKindOfClass:NSString.class] ? profile[@"gameDir"] : nil;
        NSString *newDefaultDirectory = [PLProfiles defaultGameDirectoryForProfileName:profileName versionID:versionID];
        NSString *legacyVanillaDirectory = [NSString stringWithFormat:@"vanilla/%@", PLSanitizedProfileFolderName(profileName)];
        BOOL shouldMigrate = !gameDirectory.length || [gameDirectory isEqualToString:@"."] || [gameDirectory isEqualToString:legacyVanillaDirectory];

        if (shouldMigrate) {
            if ([gameDirectory isEqualToString:legacyVanillaDirectory] && ![newDefaultDirectory isEqualToString:legacyVanillaDirectory]) {
                NSString *sourcePath = [instanceRoot stringByAppendingPathComponent:legacyVanillaDirectory];
                NSString *destinationPath = [instanceRoot stringByAppendingPathComponent:newDefaultDirectory];
                BOOL sourceIsDirectory = NO;
                BOOL destinationExists = [fileManager fileExistsAtPath:destinationPath];
                if ([fileManager fileExistsAtPath:sourcePath isDirectory:&sourceIsDirectory] && sourceIsDirectory && !destinationExists) {
                    NSError *copyError = nil;
                    if (![fileManager copyItemAtPath:sourcePath toPath:destinationPath error:&copyError]) {
                        NSLog(@"[PLProfiles] Could not migrate profile data from %@ to %@: %@", sourcePath, destinationPath, copyError.localizedDescription ?: @"unknown error");
                        continue;
                    }
                } else if (destinationExists) {
                    continue;
                }
            }
            profile[@"gameDir"] = newDefaultDirectory;
            profiles[key] = profile;
            migratedGameDirectories = YES;
        }
    }

    if (migratedGameDirectories) {
        self.profileDict[@"profiles"] = profiles;
        [self save];
    }

    return self;
}

- (id)profiles {
    return self.profileDict[@"profiles"];
}

- (id)selectedProfile {
    return self.profiles[self.selectedProfileName];
}

- (NSString *)selectedProfileName {
    return (id)self.profileDict[@"selectedProfile"];
}

- (void)setSelectedProfileName:(NSString *)name {
    self.profileDict[@"selectedProfile"] = (id)name;
    [self save];
    [NSNotificationCenter.defaultCenter postNotificationName:PLProfilesDidChangeNotification object:self];
}

- (void)save {
    saveJSONToFile(self.profileDict, self.profilePath);
}

@end
