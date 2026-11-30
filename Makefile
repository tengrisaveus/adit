APP := build/Adit.app
RES := $(APP)/Contents/Resources
SWIFT := $(wildcard hotkeys/*.swift)
PYTHON := safari_anki.py dict_format.py italian_forms.py safari-selection.js tools/build_forms.py

# Command-line helper used by the scripts (this machine's architecture).
dict_record: dict_record.m
	clang -fobjc-arc dict_record.m -framework Foundation -framework CoreServices -o dict_record

# Adit.app: self-contained, universal (Apple silicon + Intel), ad-hoc signed.
app: $(SWIFT) hotkeys/Info.plist dict_record.m $(PYTHON) $(wildcard notetype/*) $(wildcard assets/*/*)
	rm -rf $(APP)
	mkdir -p $(APP)/Contents/MacOS $(RES)/python $(RES)/notetype build/tmp
	cp hotkeys/Info.plist $(APP)/Contents/Info.plist
	swiftc -O -target arm64-apple-macos14 $(SWIFT) -o build/tmp/Adit-arm64
	swiftc -O -target x86_64-apple-macos14 $(SWIFT) -o build/tmp/Adit-x86_64
	lipo -create build/tmp/Adit-arm64 build/tmp/Adit-x86_64 -output $(APP)/Contents/MacOS/Adit
	clang -fobjc-arc -arch arm64 -arch x86_64 -mmacosx-version-min=14.0 dict_record.m \
		-framework Foundation -framework CoreServices -o $(RES)/dict_record
	cp $(PYTHON) $(RES)/python/
	cp notetype/* $(RES)/notetype/
	# Logo pack (assets/): app icon and the menu bar template image.
	cp assets/app-icon/adit.icns $(RES)/Adit.icns
	cp assets/menubar/adit-menubarTemplate.png assets/menubar/adit-menubarTemplate@2x.png $(RES)/
	codesign --force --sign - $(RES)/dict_record
	# Fixed requirement, so Screen Recording permission survives rebuilds of the ad-hoc signed app.
	codesign --force --sign - -r='designated => identifier "local.adit"' $(APP)

# Disk image to send to someone: Adit.app, a link to Applications, a read-me.
dmg: app
	rm -rf build/dmg dist/Adit.dmg
	mkdir -p build/dmg dist
	cp -R $(APP) build/dmg/
	ln -s /Applications build/dmg/Applications
	cp hotkeys/OKU-BENI.txt "build/dmg/Önce Oku.txt"
	hdiutil create -volname Adit -srcfolder build/dmg -ov -format UDZO dist/Adit.dmg

open-app: app
	open $(APP)

clean:
	rm -rf dict_record build dist

.PHONY: app dmg open-app clean
