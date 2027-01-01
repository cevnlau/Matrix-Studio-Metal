import Foundation
import Darwin
import Metal
import IOKit

/// Shared by the main-thread status view and local API. No independent timer.
final class ResourceSampler {
    private let device:MTLDevice
    private let gpu:DeviceGPUUsage
    private var previous:(time:UInt64,cpu:host_cpu_load_info_data_t?,process:Double?)?
    private var cached=[String:Any]()

    init(device:MTLDevice) {
        self.device=device
        gpu=DeviceGPUUsage(registryID:device.registryID)
    }

    func sample()->[String:Any] {
        precondition(Thread.isMainThread)
        let now=DispatchTime.now().uptimeNanoseconds
        if let last=previous,now-last.time<DeviceGPUUsage.interval {return cached}
        let gpuPercent=gpu.poll(at:now)

        let host=mach_host_self()
        defer{mach_port_deallocate(mach_task_self_,host)}
        let info=ProcessInfo.processInfo
        let cores=max(info.activeProcessorCount,1)
        let cpu=Self.read(host_cpu_load_info_data_t()) {
            host_statistics(host,HOST_CPU_LOAD_INFO,$0,$1)
        }
        let process=Self.processTime()
        var cpuPercent:Double?,appCPUPercent:Double?
        if let last=previous {
            if let cpu,let old=last.cpu {cpuPercent=Self.usage(cpu,old)}
            if let process,let prior=last.process,process>=prior {
                let seconds=Double(now-last.time)*1e-9
                appCPUPercent=min(100,100*(process-prior)/(seconds*Double(cores)))
            }
        }
        previous=(now,cpu,process)
        let vm=Self.read(vm_statistics64_data_t()) {
            host_statistics64(host,HOST_VM_INFO64,$0,$1)
        }
        let footprint=Self.read(task_vm_info_data_t()) {
            task_info(mach_task_self_,task_flavor_t(TASK_VM_INFO),$0,$1)
        }
        let total=info.physicalMemory
        let used=vm.map { pages in
            // Anonymous resident pages, wired memory and actual compressor storage.
            // Leave out purgeable pages and file-backed caches.
            let occupied=UInt64(pages.internal_page_count)+UInt64(pages.wire_count)+UInt64(pages.compressor_page_count)
            let bytes=(occupied-min(occupied,UInt64(pages.purgeable_count)))*UInt64(vm_kernel_page_size)
            return min(total,bytes)
        }
        let thermal:String
        switch info.thermalState {
        case .nominal:thermal="normal"
        case .fair:thermal="fair"
        case .serious:thermal="serious"
        case .critical:thermal="critical"
        @unknown default:thermal="unknown"
        }
        func value<T>(_ optional:T?)->Any {
            if let optional {return optional}
            return NSNull()
        }
        cached=[
            "gpuPercent":value(gpuPercent),"cpuPercent":value(cpuPercent),"appCPUPercent":value(appCPUPercent),"cores":cores,
            "memoryTotalBytes":total,"memoryUsedBytes":value(used),"appMemoryBytes":value(footprint?.phys_footprint),
            "metalAllocatedBytes":UInt64(device.currentAllocatedSize),"metalRecommendedBytes":device.recommendedMaxWorkingSetSize,
            "device":device.name,"thermal":thermal
        ]
        return cached
    }

    private static func processTime()->Double? {
        var time=timespec()
        guard clock_gettime(CLOCK_PROCESS_CPUTIME_ID,&time)==0 else{return nil}
        return Double(time.tv_sec)+Double(time.tv_nsec)*1e-9
    }

    private static func usage(_ new:host_cpu_load_info_data_t,_ old:host_cpu_load_info_data_t)->Double? {
        // Mach's per-state counters are UInt32. Subtract before widening to handle rollover.
        let a=new.cpu_ticks,b=old.cpu_ticks
        let busy=UInt64(a.0 &- b.0)+UInt64(a.1 &- b.1)+UInt64(a.3 &- b.3)
        let total=busy+UInt64(a.2 &- b.2)
        return total==0 ? nil : 100*Double(busy)/Double(total)
    }

    // Mach expresses buffer capacities in integer_t units, not bytes.
    private static func read<T>(_ initial:T,_ fetch:(UnsafeMutablePointer<integer_t>,UnsafeMutablePointer<mach_msg_type_number_t>)->kern_return_t)->T? {
        var result=initial
        let words=MemoryLayout<T>.size/MemoryLayout<integer_t>.stride
        var count=mach_msg_type_number_t(words)
        let status=withUnsafeMutablePointer(to:&result){ ptr in
            ptr.withMemoryRebound(to:integer_t.self,capacity:words){fetch($0,&count)}
        }
        return status==KERN_SUCCESS ? result:nil
    }
}

// Device-wide utilization for the exact GPU used by Metal. The registry
// property is optional. Never substitute process memory or renderer activity.
final class DeviceGPUUsage {
    static let interval:UInt64=500_000_000
    private let registryID:UInt64
    private(set) var requested:UInt64?
    private(set) var pending=false
    private var latest:Double?
    private var measured:UInt64=0

    init(registryID:UInt64){self.registryID=registryID}

    // Only the registry query leaves the main thread. Keep at most one in
    // flight and discard old readings after sleep or a stalled driver.
    func poll(at now:UInt64)->Double? {
        precondition(Thread.isMainThread)
        if !pending,requested.map({now &- $0 >= Self.interval}) ?? true {
            requested=now;pending=true
            DispatchQueue.global(qos:.utility).async { [weak self,registryID] in
                let result=Self.read(registryID)
                DispatchQueue.main.async {
                    guard let self else{return}
                    self.pending=false
                    self.measured=now
                    self.latest=result
                }
            }
        }
        return now &- measured <= 2_000_000_000 ? latest:nil
    }

    private static func read(_ id:UInt64)->Double? {
        guard id != 0,let matching=IORegistryEntryIDMatching(id) else{return nil}
        let service=IOServiceGetMatchingService(kIOMainPortDefault,matching)
        guard service != IO_OBJECT_NULL else{return nil}
        defer{IOObjectRelease(service)}
        var actual:UInt64=0
        guard IORegistryEntryGetRegistryEntryID(service,&actual)==KERN_SUCCESS,actual==id,
              let stats=IORegistryEntryCreateCFProperty(service,"PerformanceStatistics" as CFString,
                                                       kCFAllocatorDefault,0)?.takeRetainedValue() as? NSDictionary,
              let number=stats["Device Utilization %"] as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID() else{return nil}
        let percent=number.doubleValue
        return percent.isFinite && (0...100).contains(percent) ? percent:nil
    }
}
