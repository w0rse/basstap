# The Info.plist is linked into the binary and the binary is signed with an identifier, so that
# macOS asks for the System Audio Recording permission under the name "basstap".
ID = io.github.w0rse.basstap
PLIST = -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker Info.plist

basstap: basstap.swift Info.plist
	swiftc -O -swift-version 5 basstap.swift -o basstap $(PLIST)
	codesign -f -s - --identifier $(ID) basstap

# For the maintainer: basstap.zip for a GitHub release. A universal binary (Apple Silicon and Intel),
# signed with the Developer ID certificate in the keychain. Notarize it afterwards with
#   xcrun notarytool submit basstap.zip --keychain-profile basstap-notary --wait
release: basstap.swift Info.plist
	mkdir -p build
	swiftc -O -swift-version 5 -target arm64-apple-macos14.2 basstap.swift -o build/basstap-arm64 $(PLIST)
	swiftc -O -swift-version 5 -target x86_64-apple-macos14.2 basstap.swift -o build/basstap-x86_64 $(PLIST)
	lipo -create build/basstap-arm64 build/basstap-x86_64 -output build/basstap
	codesign -f --options runtime --timestamp -s "Developer ID Application" --identifier $(ID) build/basstap
	rm -f basstap.zip
	ditto -c -k build/basstap basstap.zip

clean:
	rm -rf basstap basstap.zip build

.PHONY: release clean
