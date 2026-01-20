//
//  ExternalVolume.swift
//  Ejectify
//
//  Created by Niels Mouthaan on 21/11/2020.
//

import Foundation

private enum VolumeComponent: Int {
    case root = 1
}

private enum VolumeReservedNames: String {
    case EFI = "EFI"
    case Volumes = "Volumes"
}

class ExternalVolume {
    
    static let sharedDASession: DASession? = DASessionCreate(kCFAllocatorDefault)
    
    let disk: DADisk
    let id: String
    let name: String
    let url: NSURL
    
    private static var userDefaultsKeyPrefixVolume = "volume."
    var enabled: Bool {
        get {
            return UserDefaults.standard.object(forKey: ExternalVolume.userDefaultsKeyPrefixVolume + id) != nil ? UserDefaults.standard.bool(forKey: ExternalVolume.userDefaultsKeyPrefixVolume + id) : true // By default all volumes automatically unmount
        }
        set {
            UserDefaults.standard.set(newValue, forKey: ExternalVolume.userDefaultsKeyPrefixVolume + id)
            UserDefaults.standard.synchronize()
        }
    }
    
    init(disk: DADisk, id: String, name: String, url: NSURL) {
        self.disk = disk
        self.id = id
        self.name = name
        self.url = url
    }
    
    func unmount(force: Bool = false) {
        let option = force ? kDADiskUnmountOptionForce : kDADiskUnmountOptionDefault
        if (force) {
            killExecutions()
        }
        DADiskUnmount(disk, DADiskUnmountOptions(option), { disk, dissenter, context in
            dissenter?.log()
        }, nil)
    }
    
    func killExecutions() {
        func executablePath(for pid: pid_t) -> String? {
            var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
            let result = proc_pidpath(pid, &buffer, UInt32(buffer.count))

            guard result > 0 else { return nil }
            return String(cString: buffer)
        }
        
        func allPids() -> [pid_t] {
            let count = proc_listallpids(nil, 0)
            guard count > 0 else { return [] }

            var pids = Array<pid_t>(repeating: 0, count: Int(count))
            let bytes = proc_listallpids(&pids, Int32(MemoryLayout<pid_t>.stride) * Int32(count))

            let actualCount = bytes / Int32(MemoryLayout<pid_t>.stride)
            return Array(pids.prefix(Int(actualCount)))
        }
        
        func isProcessAlive(pid: pid_t) -> Bool {
            return kill(pid, 0) == 0
        }
        
        guard let drivePath = url.path else { return }
        let normalizedMount = (drivePath as NSString).standardizingPath + "/"
        
        for pid in allPids() {
            guard let path = executablePath(for: pid) else {
                continue
            }

            let normalizedPath = (path as NSString).standardizingPath

            guard normalizedPath.hasPrefix(normalizedMount) else {
                continue
            }
            
            kill(pid, SIGKILL)
            
            var attempts = 100
            while attempts > 0 && isProcessAlive(pid: pid) {
                usleep(10_000) // 0.01s
                attempts -= 1
            }
        }
        
        usleep(100_000) // 0.1s
    }
    
    func mount() {
        DADiskMount(disk, nil, DADiskMountOptions(kDADiskMountOptionDefault), { disk, dissenter, context in
            dissenter?.log()
        }, nil)
    }
    
    static func mountedVolumes() -> [ExternalVolume] {
        guard let mountedVolumeURLs = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys:nil, options: []) else {
            return []
        }
        
        let mountedVolumes = mountedVolumeURLs.filter {
            ExternalVolume.isVolumeURL($0)
        }.compactMap {
            ExternalVolume.fromURL(url: $0)
        }
        
        return mountedVolumes
    }
    
    static func isVolumeURL(_ url: URL) -> Bool {
        url.pathComponents.count > 1 && url.pathComponents[VolumeComponent.root.rawValue] == VolumeReservedNames.Volumes.rawValue
    }
    
    static func fromURL(url: URL) -> ExternalVolume? {
        guard let session = ExternalVolume.sharedDASession else {
            return nil
        }
        
        guard let disk = DADiskCreateFromVolumePath(kCFAllocatorDefault, session, url as CFURL) else {
            return nil
        }
        
        if disk.isDiskImage() {
            return nil
        }
        
        return ExternalVolume.fromDisk(disk: disk)
    }
    
    static func fromDisk(disk: DADisk) -> ExternalVolume? {
        guard let diskInfo = DADiskCopyDescription(disk) as? [NSString: Any] else {
            return nil
        }
        
        guard let name = diskInfo[kDADiskDescriptionVolumeNameKey] as? String,
              let uuid = diskInfo[kDADiskDescriptionVolumeUUIDKey],
              let url = diskInfo[kDADiskDescriptionVolumePathKey] as? NSURL
        else {
            return nil
        }

        guard name != VolumeReservedNames.EFI.rawValue else {
            return nil
        }
       
        let volumeUuid = uuid as! CFUUID
        guard let id = CFUUIDCreateString(kCFAllocatorDefault, volumeUuid) else {
            return nil
        }
        
        return ExternalVolume(disk: disk, id: id as String, name: name, url: url)
    }
}
