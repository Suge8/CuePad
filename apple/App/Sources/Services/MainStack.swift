import Foundation

/// 主线程卡住时从看守线程取它此刻的调用栈：挂起它、读寄存器、顺帧指针把返回地址拷进事先分配好的缓冲区、恢复。
/// 挂着的那段里主线程可能正握着 malloc、Swift 运行时或 dyld 的锁，看守碰任何一把就和它互等到死：这段只调 mach 的系统调用、只写缓冲区，
/// 不分配、不拿锁、不碰类实例与泛型元数据（`init` 里先备好），读栈用 `vm_read_overwrite`（地址不对只返回错误，不崩）。
/// 地址换成镜像与偏移在恢复之后做（`FreezeNote.add`）。缓冲区只在看守的串行队列上用，所以标成可跨线程。帧指针链只在 arm64 上走（Apple 的 arm64 ABI 一律留帧指针）；别的架构不取。
nonisolated struct MainStack: @unchecked Sendable {
    static let depth = 256

    private let thread: thread_act_t
    private let registers: UnsafeMutablePointer<UInt64>
    private let registerWords: mach_msg_type_number_t
    private let pair: UnsafeMutablePointer<UInt>
    private let addresses: UnsafeMutablePointer<UInt>
    /// 系统库（arm64e）存进栈里的返回地址高位带指针签名、async 帧的帧指针高位带标记，按用户空间地址的位数抹掉
    private let addressMask: UInt

    /// 在主线程上调：记下的是调用它的线程。只建一次，缓冲区随进程常驻。
    init() {
        thread = pthread_mach_thread_np(pthread_self())
        #if arch(arm64)
        registerWords = mach_msg_type_number_t(MemoryLayout<arm_thread_state64_t>.size / MemoryLayout<natural_t>.size)
        #else
        registerWords = 0
        #endif
        registers = .allocate(capacity: Int(registerWords + 1) / 2)
        pair = .allocate(capacity: 2)
        addresses = .allocate(capacity: Self.depth)
        var bits: Int32 = 0, size = MemoryLayout<Int32>.size
        sysctlbyname("machdep.virtual_address_size", &bits, &size, nil, 0)
        addressMask = bits > 0 ? (1 << UInt(bits)) - 1 : .max
    }

    /// 栈顶在前；挂起或读寄存器失败（线程已没了）返回空。
    func sample() -> [UInt] {
        #if arch(arm64)
        let state = UnsafeMutableRawPointer(registers).assumingMemoryBound(to: natural_t.self)
        let pairAddress = vm_address_t(UInt(bitPattern: pair))
        var words = registerWords
        var depth = 0
        guard thread_suspend(thread) == KERN_SUCCESS else { return [] }
        if thread_get_state(thread, ARM_THREAD_STATE64, state, &words) == KERN_SUCCESS {
            // arm_thread_state64_t：x0…x28、fp(x29)、lr(x30)、sp、pc，各 8 字节
            addresses[0] = UInt(registers[32])
            addresses[1] = UInt(registers[30])
            depth = 2
            var frame = UInt(registers[29])
            var read: vm_size_t = 0
            while depth < Self.depth, frame != 0, frame & 7 == 0,
                  vm_read_overwrite(mach_task_self_, vm_address_t(frame), 16, pairAddress, &read) == KERN_SUCCESS, pair[1] != 0 {
                addresses[depth] = pair[1]
                depth += 1
                // Swift 的 async 函数存下的上一帧指针第 60 位置了 1（标记异步帧），抹掉才是栈上的地址
                let next = pair[0] & addressMask
                guard next > frame else { break }
                frame = next
            }
        }
        thread_resume(thread)
        let stack = (0..<depth).map { addresses[$0] & addressMask }
        // lr 在非叶子函数里就是帧链的第一个返回地址（叶子函数没存帧，lr 才是它的调用方）
        return depth > 2 && stack[1] == stack[2] ? [stack[0]] + stack[2...] : stack
        #else
        return []
        #endif
    }
}
