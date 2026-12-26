// Sahte istemci (yalnız test fikstürü): hiçbir şey yapmadan bekler. Derleme numarası ve kimlik, derleme anında
// gömülen Info.plist ve ad-hoc imzayla verilir; `-DIMPOSTOR` aynı kimlikte farklı kod üretir.
import Darwin
import Foundation

#if IMPOSTOR
let marker = "impostor"
#else
let marker = "client"
#endif
FileHandle.standardOutput.write(Data("\(marker) hazır\n".utf8))
while true { sleep(1) }
