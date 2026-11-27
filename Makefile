# The Info.plist is linked into the binary and the binary is signed with an identifier, so that
# macOS asks for the System Audio Recording permission under the name "basstap".
basstap: basstap.swift Info.plist
	swiftc -O -swift-version 5 basstap.swift -o basstap \
		-Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker Info.plist
	codesign -f -s - --identifier local.basstap basstap

clean:
	rm -f basstap

.PHONY: clean
