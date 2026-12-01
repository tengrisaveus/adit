SWIFT := $(wildcard hotkeys/*.swift)
PYTHON := safari_anki.py dict_format.py italian_forms.py safari-selection.js tools/build_forms.py
SOURCES := $(SWIFT) hotkeys/Info.plist dict_record.m $(PYTHON) $(wildcard notetype/*) $(wildcard assets/*/*)

# Command-line helper used by the scripts (this machine's architecture).
dict_record: dict_record.m
	clang -fobjc-arc dict_record.m -framework Foundation -framework CoreServices -o dict_record

# $(1) app path, $(2) extra swiftc flags, $(3) bundle id, $(4) name.
# Self-contained, universal (Apple silicon + Intel), ad-hoc signed.
define build_app
	rm -rf "$(1)"
	mkdir -p "$(1)/Contents/MacOS" "$(1)/Contents/Resources/python" "$(1)/Contents/Resources/notetype" build/tmp
	cp hotkeys/Info.plist "$(1)/Contents/Info.plist"
	/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $(3)" -c "Set :CFBundleName $(4)" \
		-c "Set :CFBundleDisplayName $(4)" "$(1)/Contents/Info.plist"
	swiftc -O $(2) -target arm64-apple-macos14 $(SWIFT) -o build/tmp/Adit-arm64
	swiftc -O $(2) -target x86_64-apple-macos14 $(SWIFT) -o build/tmp/Adit-x86_64
	lipo -create build/tmp/Adit-arm64 build/tmp/Adit-x86_64 -output "$(1)/Contents/MacOS/Adit"
	clang -fobjc-arc -arch arm64 -arch x86_64 -mmacosx-version-min=14.0 dict_record.m \
		-framework Foundation -framework CoreServices -o "$(1)/Contents/Resources/dict_record"
	cp $(PYTHON) "$(1)/Contents/Resources/python/"
	cp notetype/* "$(1)/Contents/Resources/notetype/"
	# Logo pack (assets/): app icon and the menu bar template image.
	cp assets/app-icon/adit.icns "$(1)/Contents/Resources/Adit.icns"
	cp assets/menubar/adit-menubarTemplate.png assets/menubar/adit-menubarTemplate@2x.png "$(1)/Contents/Resources/"
	codesign --force --sign - "$(1)/Contents/Resources/dict_record"
	# Fixed requirement, so Screen Recording permission survives rebuilds of the ad-hoc signed app.
	codesign --force --sign - -r='designated => identifier "$(3)"' "$(1)"
endef

app: $(SOURCES)
	$(call build_app,build/Adit.app,,local.adit,Adit)

# A separate "Adit Test": own bundle id, settings folder and data, ⌃⌥ shortcuts.
# Runs next to Adit without touching it.
test-app: $(SOURCES)
	$(call build_app,build/AditTest.app,-D ADIT_TEST,local.adit.test,Adit Test)

# Disk image to send to someone: Adit.app, a link to Applications, a read-me.
dmg: app
	rm -rf build/dmg dist/Adit.dmg
	mkdir -p build/dmg dist
	cp -R build/Adit.app build/dmg/
	ln -s /Applications build/dmg/Applications
	cp hotkeys/OKU-BENI.txt "build/dmg/Read Me - Önce Oku.txt"
	hdiutil create -volname Adit -srcfolder build/dmg -ov -format UDZO dist/Adit.dmg

open-app: app
	open build/Adit.app

open-test: test-app
	open build/AditTest.app

clean:
	rm -rf dict_record build dist

.PHONY: app test-app dmg open-app open-test clean
