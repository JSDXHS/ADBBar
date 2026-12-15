import Foundation

public struct APKMetadata: Equatable, Sendable {
    public let packageName: String?
    public let versionName: String?

    public init(packageName: String?, versionName: String?) {
        self.packageName = packageName
        self.versionName = versionName
    }
}

public enum APKMetadataParser {
    // WHY: macOS 普通用户环境默认只有 adb（无 aapt/aapt2），
    // 直接通过系统自带 /usr/bin/unzip 读出 AndroidManifest.xml 并用纯 Swift 解析二进制 AXML，
    // 即可零外部依赖地在安装前/失败后精确拿到包名与版本名。
    public static func extractMetadata(from apkURL: URL) async -> APKMetadata {
        do {
            let result = try await ProcessRunner.run(
                executablePath: "/usr/bin/unzip",
                arguments: ["-p", apkURL.path, "AndroidManifest.xml"],
                timeout: 10
            )
            guard result.isSuccess, !result.stdoutData.isEmpty else {
                return APKMetadata(packageName: nil, versionName: nil)
            }
            return parseBinaryManifest(data: result.stdoutData)
        } catch {
            return APKMetadata(packageName: nil, versionName: nil)
        }
    }

    public static func parseBinaryManifest(data: Data) -> APKMetadata {
        guard data.count >= 8 else {
            return APKMetadata(packageName: nil, versionName: nil)
        }
        let xmlType = data.readUInt16LE(at: 0)
        // RES_XML_TYPE = 0x0003
        guard xmlType == 0x0003 else {
            return APKMetadata(packageName: nil, versionName: nil)
        }

        let headerSize = Int(data.readUInt16LE(at: 2))
        var offset = max(headerSize, 8)
        var stringPool: [String] = []

        while offset + 8 <= data.count {
            let chunkType = data.readUInt16LE(at: offset)
            let chunkHeaderSize = Int(data.readUInt16LE(at: offset + 2))
            let chunkSize = Int(data.readUInt32LE(at: offset + 4))
            guard chunkSize >= 8, offset + chunkSize <= data.count else { break }

            // RES_STRING_POOL_TYPE = 0x0001
            if chunkType == 0x0001 {
                stringPool = parseStringPool(data: data, chunkOffset: offset, chunkSize: chunkSize)
            }
            // RES_XML_START_ELEMENT_TYPE = 0x0102
            else if chunkType == 0x0102 && !stringPool.isEmpty {
                if let parsed = parseStartElementIfManifest(
                    data: data,
                    chunkOffset: offset,
                    chunkHeaderSize: chunkHeaderSize,
                    chunkSize: chunkSize,
                    stringPool: stringPool
                ) {
                    return parsed
                }
            }

            offset += chunkSize
        }

        return APKMetadata(packageName: nil, versionName: nil)
    }

    private static func parseStringPool(data: Data, chunkOffset: Int, chunkSize: Int) -> [String] {
        guard chunkOffset + 28 <= data.count else { return [] }
        let stringCount = Int(data.readUInt32LE(at: chunkOffset + 8))
        let flags = data.readUInt32LE(at: chunkOffset + 16)
        let stringsStart = Int(data.readUInt32LE(at: chunkOffset + 20))
        let isUTF8 = (flags & 0x0000_0100) != 0

        let offsetsTableStart = chunkOffset + 28
        let stringsBase = chunkOffset + stringsStart
        let chunkEnd = chunkOffset + chunkSize
        guard stringsBase <= chunkEnd, offsetsTableStart + stringCount * 4 <= chunkEnd else {
            return []
        }

        var result: [String] = []
        result.reserveCapacity(stringCount)

        for index in 0..<stringCount {
            let relOffset = Int(data.readUInt32LE(at: offsetsTableStart + index * 4))
            let strPos = stringsBase + relOffset
            guard strPos < chunkEnd else {
                result.append("")
                continue
            }
            if isUTF8 {
                // UTF-8 格式先编码 UTF-16 长度，再编码实际 UTF-8 字节长度（均为 1~2 字节变长值）
                var cursor = strPos
                _ = readLength8(data: data, cursor: &cursor, limit: chunkEnd)
                let byteLen = readLength8(data: data, cursor: &cursor, limit: chunkEnd)
                guard byteLen >= 0, cursor + byteLen <= chunkEnd else {
                    result.append("")
                    continue
                }
                let slice = data.subdata(in: cursor..<(cursor + byteLen))
                result.append(String(data: slice, encoding: .utf8) ?? "")
            } else {
                // UTF-16LE 格式使用 2 字节（或高位设 0x8000 的 4 字节）字符长度前缀
                var cursor = strPos
                let charCount = readLength16(data: data, cursor: &cursor, limit: chunkEnd)
                let byteLen = charCount * 2
                guard charCount >= 0, cursor + byteLen <= chunkEnd else {
                    result.append("")
                    continue
                }
                let slice = data.subdata(in: cursor..<(cursor + byteLen))
                result.append(String(data: slice, encoding: .utf16LittleEndian) ?? "")
            }
        }
        return result
    }

    private static func parseStartElementIfManifest(
        data: Data,
        chunkOffset: Int,
        chunkHeaderSize: Int,
        chunkSize: Int,
        stringPool: [String]
    ) -> APKMetadata? {
        // ResXMLTree_node header (16B) + ResXMLTree_attrExt (20B) = 36B minimum
        guard chunkOffset + chunkHeaderSize + 20 <= chunkOffset + chunkSize else {
            return nil
        }
        let extOffset = chunkOffset + chunkHeaderSize
        let nameIdx = Int(data.readUInt32LE(at: extOffset + 4))
        guard nameIdx >= 0, nameIdx < stringPool.count, stringPool[nameIdx] == "manifest" else {
            return nil
        }

        let attributeStart = Int(data.readUInt16LE(at: extOffset + 8))
        let attributeSize = Int(data.readUInt16LE(at: extOffset + 10))
        let attributeCount = Int(data.readUInt16LE(at: extOffset + 12))
        guard attributeSize >= 20 else { return nil }

        let attrsBase = extOffset + attributeStart
        let chunkEnd = chunkOffset + chunkSize

        var packageName: String?
        var versionName: String?

        for i in 0..<attributeCount {
            let attrOffset = attrsBase + i * attributeSize
            guard attrOffset + 20 <= chunkEnd else { break }

            let attrNameIdx = Int(data.readUInt32LE(at: attrOffset + 4))
            guard attrNameIdx >= 0, attrNameIdx < stringPool.count else { continue }
            let attrName = stringPool[attrNameIdx]

            let rawValueIdx = Int(Int32(bitPattern: data.readUInt32LE(at: attrOffset + 8)))
            let typedValueType = data[attrOffset + 15] // Res_value.dataType (size 2B + res0 1B + dataType 1B)
            let typedValueData = Int(Int32(bitPattern: data.readUInt32LE(at: attrOffset + 16)))

            let resolvedValue: String? = {
                if rawValueIdx >= 0 && rawValueIdx < stringPool.count {
                    return stringPool[rawValueIdx]
                }
                // TYPE_STRING = 0x03
                if typedValueType == 0x03 && typedValueData >= 0 && typedValueData < stringPool.count {
                    return stringPool[typedValueData]
                }
                return nil
            }()

            if attrName == "package", let resolvedValue, !resolvedValue.isEmpty {
                packageName = resolvedValue
            } else if attrName == "versionName", let resolvedValue, !resolvedValue.isEmpty {
                versionName = resolvedValue
            }
        }

        return APKMetadata(packageName: packageName, versionName: versionName)
    }

    private static func readLength8(data: Data, cursor: inout Int, limit: Int) -> Int {
        guard cursor < limit else { return 0 }
        let first = Int(data[cursor])
        cursor += 1
        if (first & 0x80) != 0 {
            guard cursor < limit else { return 0 }
            let second = Int(data[cursor])
            cursor += 1
            return ((first & 0x7F) << 8) | second
        }
        return first
    }

    private static func readLength16(data: Data, cursor: inout Int, limit: Int) -> Int {
        guard cursor + 2 <= limit else { return 0 }
        let first = Int(data.readUInt16LE(at: cursor))
        cursor += 2
        if (first & 0x8000) != 0 {
            guard cursor + 2 <= limit else { return 0 }
            let second = Int(data.readUInt16LE(at: cursor))
            cursor += 2
            return ((first & 0x7FFF) << 16) | second
        }
        return first
    }
}

private extension Data {
    func readUInt16LE(at offset: Int) -> UInt16 {
        guard offset + 2 <= count else { return 0 }
        return UInt16(self[offset]) | (UInt16(self[offset + 1]) << 8)
    }

    func readUInt32LE(at offset: Int) -> UInt32 {
        guard offset + 4 <= count else { return 0 }
        return UInt32(self[offset])
            | (UInt32(self[offset + 1]) << 8)
            | (UInt32(self[offset + 2]) << 16)
            | (UInt32(self[offset + 3]) << 24)
    }
}
