//
//  Disk.swift
//  TimeMachineEjector
//

import Foundation
import os

enum Disk {
    struct Info: Decodable, Equatable {
        struct PhysicalStore: Decodable, Equatable {
            let deviceIdentifier: String

            enum CodingKeys: String, CodingKey {
                case deviceIdentifier = "APFSPhysicalStore"
            }
        }

        let parentWholeDisk: String
        let volumeUUID: String?
        /// アンマウント中のボリュームでは空文字になる。
        let mountPoint: String?
        let physicalStores: [PhysicalStore]?
        /// ロックできないボリュームやディスクには Locked が無い。
        var isLocked: Bool?

        enum CodingKeys: String, CodingKey {
            case parentWholeDisk = "ParentWholeDisk"
            case volumeUUID = "VolumeUUID"
            case mountPoint = "MountPoint"
            case physicalStores = "APFSPhysicalStores"
            case isLocked = "Locked"
        }

        var isMounted: Bool {
            mountPoint?.isEmpty == false
        }
    }

    static func parseInfo(_ data: Data) -> Info? {
        try? PropertyListDecoder().decode(Info.self, from: data)
    }

    /// `target` はマウントポイント・ボリューム UUID・デバイス識別子のいずれでもよい。
    /// UUID ならアンマウント中でも、ディスクが接続されていれば情報が返る。
    static func info(for target: String, runner: any CommandRunning = CommandRunner()) async -> Info? {
        guard
            let result = await runner.diskutil("info", "-plist", target),
            result.isSuccess
        else {
            return nil
        }
        return parseInfo(result.output)
    }

    /// APFS のボリュームの ParentWholeDisk は合成されたコンテナなので、物理ストアをたどって実ディスクを求める。
    /// 実ディスクごとアンマウントすれば、Finder の取り出しと同じく同じディスク上の他のボリュームも外れる。
    static func physicalWholeDisk(of info: Info) async -> String {
        guard
            let store = info.physicalStores?.first,
            let storeInfo = await self.info(for: store.deviceIdentifier)
        else {
            return info.parentWholeDisk
        }
        return storeInfo.parentWholeDisk
    }

    /// 物理的な取り出しはしない。ディスクを挿したままにしておけば Back Up Now やスケジュールのバックアップでマウントし直せるため。
    static func unmountDisk(_ wholeDisk: String) async -> Bool {
        guard let result = await CommandRunner().diskutil("unmountDisk", wholeDisk) else {
            return false
        }
        if !result.isSuccess {
            Logger.app.error("diskutil unmountDisk \(wholeDisk, privacy: .public) failed (\(result.exitStatus)): \(result.errorOutput, privacy: .public)")
        }
        return result.isSuccess
    }

    /// 暗号化されたボリュームは取り出すとロックされ、そのままではマウントできないので、キーチェーンのパスワードで解除する。
    static func mount(
        _ volumeUUID: String,
        runner: any CommandRunning = CommandRunner(),
        keychain: any KeychainReading = KeychainReader()
    ) async -> Bool {
        guard let result = await runner.diskutil("mount", volumeUUID) else {
            return false
        }
        if result.isSuccess {
            return true
        }
        Logger.app.error("diskutil mount \(volumeUUID, privacy: .public) failed (\(result.exitStatus)): \(result.errorOutput, privacy: .public)")
        guard await info(for: volumeUUID, runner: runner)?.isLocked == true else {
            return false
        }
        return await unlock(volumeUUID, runner: runner, keychain: keychain)
    }

    /// `unlockVolume` はロックの解除に続けてマウントもする。
    private static func unlock(_ volumeUUID: String, runner: any CommandRunning, keychain: any KeychainReading) async -> Bool {
        guard
            let password = await keychain.password(for: volumeUUID),
            let result = await runner.diskutil("apfs", "unlockVolume", volumeUUID, "-stdinpassphrase", stdin: password)
        else {
            return false
        }
        guard result.isSuccess else {
            Logger.app.error("diskutil apfs unlockVolume \(volumeUUID, privacy: .public) failed (\(result.exitStatus)): \(result.errorOutput, privacy: .public)")
            return false
        }
        guard await info(for: volumeUUID, runner: runner)?.isMounted == true else {
            Logger.app.error("Unlocked \(volumeUUID, privacy: .public) but it isn't mounted")
            return false
        }
        Logger.app.notice("Unlocked and mounted \(volumeUUID, privacy: .public)")
        return true
    }
}
