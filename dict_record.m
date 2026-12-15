#import <Foundation/Foundation.h>
#import <CoreServices/CoreServices.h>
#import <dlfcn.h>

typedef CFSetRef (*CopyAvailableDictionariesFn)(void);
typedef CFStringRef (*DictionaryGetShortNameFn)(DCSDictionaryRef);
typedef CFStringRef (*DictionaryGetNameFn)(DCSDictionaryRef);
typedef CFArrayRef (*CopyRecordsFn)(DCSDictionaryRef, CFStringRef, uint64_t, int64_t);
typedef CFStringRef (*RecordCopyDataFn)(CFTypeRef, long);
typedef CFStringRef (*RecordGetHeadwordFn)(CFTypeRef);

static const char *kDictionaryServicesPath =
    "/System/Library/Frameworks/CoreServices.framework/Versions/A/Frameworks/"
    "DictionaryServices.framework/Versions/A/DictionaryServices";

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        void *handle = dlopen(kDictionaryServicesPath, RTLD_LAZY);
        if (!handle) {
            fprintf(stderr, "Could not open DictionaryServices.\n");
            return 1;
        }

        CopyAvailableDictionariesFn copyAvailable =
            (CopyAvailableDictionariesFn)dlsym(handle, "DCSCopyAvailableDictionaries");
        DictionaryGetShortNameFn getShortName =
            (DictionaryGetShortNameFn)dlsym(handle, "DCSDictionaryGetShortName");
        DictionaryGetNameFn getName =
            (DictionaryGetNameFn)dlsym(handle, "DCSDictionaryGetName");
        // Optional: the dictionary's identifier (com.apple.dictionary.…).
        DictionaryGetNameFn getIdentifier =
            (DictionaryGetNameFn)dlsym(handle, "DCSDictionaryGetIdentifier");
        CopyRecordsFn copyRecords =
            (CopyRecordsFn)dlsym(handle, "DCSCopyRecordsForSearchString");
        RecordCopyDataFn copyData =
            (RecordCopyDataFn)dlsym(handle, "DCSRecordCopyData");
        RecordGetHeadwordFn getHeadword =
            (RecordGetHeadwordFn)dlsym(handle, "DCSRecordGetHeadword");

        if (!copyAvailable || !getShortName || !getName || !copyRecords || !copyData || !getHeadword) {
            fprintf(stderr, "Required DictionaryServices functions are unavailable.\n");
            dlclose(handle);
            return 1;
        }

        CFSetRef dictionaries = copyAvailable();
        if (!dictionaries) {
            fprintf(stderr, "Could not enumerate dictionaries.\n");
            dlclose(handle);
            return 1;
        }

        CFIndex count = CFSetGetCount(dictionaries);
        const void **values = malloc(sizeof(void *) * (size_t)count);
        CFSetGetValues(dictionaries, values);

        if (argc == 2 && strcmp(argv[1], "--list") == 0) {
            for (CFIndex i = 0; i < count; i++) {
                DCSDictionaryRef dictionary = (DCSDictionaryRef)values[i];
                CFStringRef shortNameRef = getShortName(dictionary);
                CFStringRef nameRef = getName(dictionary);

                if (!shortNameRef) continue;

                NSString *shortName = (__bridge NSString *)shortNameRef;
                NSString *name = nameRef ? (__bridge NSString *)nameRef : @"";
                CFStringRef identifierRef = getIdentifier ? getIdentifier(dictionary) : NULL;
                NSString *identifier = identifierRef ? (__bridge NSString *)identifierRef : @"";
                printf("%s\t%s\t%s\n", shortName.UTF8String, name.UTF8String, identifier.UTF8String);
            }

            free(values);
            CFRelease(dictionaries);
            dlclose(handle);
            return 0;
        }

        // --all <dictionary> <word> [required-text]: every record whose headword
        // is the word (lead¹, lead²), each followed by a record separator.
        BOOL all = argc > 1 && strcmp(argv[1], "--all") == 0;
        if (all) {
            argc--;
            argv++;
        }

        if (argc != 3 && argc != 4) {
            fprintf(stderr, "Usage: dict_record <dictionary-short-name-or-identifier> <word> [required-text]\n");
            fprintf(stderr, "       required-text: only records whose XHTML contains it,\n");
            fprintf(stderr, "       e.g. 'id=\"i_' for the Italian side of Italian - English\n");
            fprintf(stderr, "       dict_record --all <dictionary> <word> [required-text]\n");
            fprintf(stderr, "       dict_record --list\n");
            free(values);
            CFRelease(dictionaries);
            dlclose(handle);
            return 1;
        }

        NSString *wantedDictionary = [NSString stringWithUTF8String:argv[1]];
        NSString *word = [NSString stringWithUTF8String:argv[2]];
        DCSDictionaryRef selected = NULL;

        for (CFIndex i = 0; i < count; i++) {
            DCSDictionaryRef dictionary = (DCSDictionaryRef)values[i];
            CFStringRef shortNameRef = getShortName(dictionary);
            if (!shortNameRef) continue;

            NSString *shortName = (__bridge NSString *)shortNameRef;
            CFStringRef identifierRef = getIdentifier ? getIdentifier(dictionary) : NULL;
            if ([shortName isEqualToString:wantedDictionary] ||
                (identifierRef && [(__bridge NSString *)identifierRef isEqualToString:wantedDictionary])) {
                selected = dictionary;
                break;
            }
        }

        if (!selected) {
            fprintf(stderr, "Dictionary not found: %s\n", wantedDictionary.UTF8String);
            free(values);
            CFRelease(dictionaries);
            dlclose(handle);
            return 1;
        }

        CFArrayRef records = copyRecords(selected, (__bridge CFStringRef)word, 0, 20);
        if (!records || CFArrayGetCount(records) == 0) {
            fprintf(stderr, "No dictionary entry found for: %s\n", word.UTF8String);
            if (records) CFRelease(records);
            free(values);
            CFRelease(dictionaries);
            dlclose(handle);
            return 1;
        }

        // Bilingual dictionaries hold both directions: "fare" is also the
        // English noun. With a required text, skip records without it.
        NSString *required = argc == 4 ? [NSString stringWithUTF8String:argv[3]] : nil;
        NSMutableArray *usable = [NSMutableArray array];
        for (CFIndex i = 0; i < CFArrayGetCount(records); i++) {
            CFTypeRef record = CFArrayGetValueAtIndex(records, i);
            if (required) {
                CFStringRef xhtml = copyData(record, 0);
                BOOL keep = xhtml && [(__bridge NSString *)xhtml containsString:required];
                if (xhtml) CFRelease(xhtml);
                if (!keep) continue;
            }
            [usable addObject:(__bridge id)record];
        }
        if (usable.count == 0) {
            fprintf(stderr, "No dictionary entry found for: %s\n", word.UTF8String);
            CFRelease(records);
            free(values);
            CFRelease(dictionaries);
            dlclose(handle);
            return 1;
        }

        if (all) {
            for (id candidate in usable) {
                CFTypeRef record = (__bridge CFTypeRef)candidate;
                CFStringRef headwordRef = getHeadword(record);
                if (!headwordRef ||
                    [(__bridge NSString *)headwordRef caseInsensitiveCompare:word] != NSOrderedSame) continue;
                CFStringRef xhtml = copyData(record, 0);
                if (!xhtml) continue;
                printf("%s\x1e", [(__bridge NSString *)xhtml UTF8String]);
                CFRelease(xhtml);
            }
            CFRelease(records);
            free(values);
            CFRelease(dictionaries);
            dlclose(handle);
            return 0;
        }

        CFTypeRef chosenRecord = NULL;
        for (id candidate in usable) {
            CFTypeRef record = (__bridge CFTypeRef)candidate;
            CFStringRef headwordRef = getHeadword(record);
            if (!headwordRef) continue;

            NSString *headword = (__bridge NSString *)headwordRef;
            if ([headword caseInsensitiveCompare:word] == NSOrderedSame) {
                chosenRecord = record;
                break;
            }
        }

        if (!chosenRecord) {
            chosenRecord = (__bridge CFTypeRef)usable[0];
        }

        CFStringRef data = copyData(chosenRecord, 0);
        if (!data) {
            fprintf(stderr, "Could not retrieve dictionary XHTML.\n");
            CFRelease(records);
            free(values);
            CFRelease(dictionaries);
            dlclose(handle);
            return 1;
        }

        printf("%s\n", [(__bridge NSString *)data UTF8String]);

        CFRelease(data);
        CFRelease(records);
        free(values);
        CFRelease(dictionaries);
        dlclose(handle);
    }

    return 0;
}
