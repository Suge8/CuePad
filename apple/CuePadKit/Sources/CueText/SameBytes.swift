import Foundation

extension StringProtocol {
    /// 逐字节一样。`==` 按规范等价比：「é」写成一个字符与写成 e 加重音算相等，拿它认"变没变"，只差写法的改动就丢了，指纹也对不上。
    /// 直接比内存，不用 `utf8.elementsEqual`：它一个字节一个字节地走，同步落一页原样的记录要多花六倍的指令。
    /// 从 iCloud 来的文字是 NSString 桥接的，内存不连着，先换成连着的。
    public func sameBytes(as other: some StringProtocol) -> Bool {
        let same = utf8.withContiguousStorageIfAvailable { mine in
            other.utf8.withContiguousStorageIfAvailable { theirs in
                mine.count == theirs.count && (mine.isEmpty || memcmp(mine.baseAddress!, theirs.baseAddress!, mine.count) == 0)
            }
        }
        if let same = same ?? nil { return same }
        var mine = String(self), theirs = String(other)
        mine.makeContiguousUTF8()
        theirs.makeContiguousUTF8()
        return mine.sameBytes(as: theirs)
    }
}
