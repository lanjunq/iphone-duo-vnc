import Foundation

/// Test-only bridge to the SRP server functions exported by macOS's libcorecrypto (the library
/// screensharingd uses), loaded with dlsym. Used as an oracle for the client implementation.
final class CoreCryptoSRP {
    typealias PtrFn = @convention(c) () -> UnsafeRawPointer
    typealias CtxInit = @convention(c) (UnsafeMutableRawPointer, UnsafeRawPointer, UnsafeRawPointer) -> Int32
    typealias GenVerifier = @convention(c) (UnsafeMutableRawPointer, UnsafePointer<CChar>, Int, UnsafeRawPointer, Int,
                                             UnsafeRawPointer, UnsafeMutableRawPointer) -> Int32
    typealias Rng = @convention(c) (UnsafeMutablePointer<Int32>?) -> UnsafeMutableRawPointer
    typealias ServerPub = @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer, UnsafeRawPointer,
                                          UnsafeMutableRawPointer) -> Int32
    typealias ServerCompute = @convention(c) (UnsafeMutableRawPointer, UnsafePointer<CChar>, Int, UnsafeRawPointer,
                                              UnsafeRawPointer) -> Int32
    typealias ServerVerify = @convention(c) (UnsafeMutableRawPointer, UnsafeRawPointer, UnsafeMutableRawPointer) -> Bool
    typealias SessionKey = @convention(c) (UnsafeMutableRawPointer, UnsafeMutablePointer<Int>) -> UnsafeRawPointer

    let handle: UnsafeMutableRawPointer
    init?() {
        guard let h = dlopen("/usr/lib/system/libcorecrypto.dylib", RTLD_NOW) else { return nil }
        handle = h
    }
    func sym<T>(_ name: String, _: T.Type) -> T { unsafeBitCast(dlsym(handle, name)!, to: T.self) }

    struct Server { let ctx: UnsafeMutableRawPointer; let B: [UInt8] }

    func server(password: [UInt8], salt: [UInt8]) throws -> Server {
        let ctx = UnsafeMutableRawPointer.allocate(byteCount: 1 << 16, alignment: 16)
        ctx.initializeMemory(as: UInt8.self, repeating: 0, count: 1 << 16)
        let di = sym("ccsha512_di", PtrFn.self)()
        let gp = sym("ccsrp_gp_rfc5054_4096", PtrFn.self)()
        _ = sym("ccsrp_ctx_init", CtxInit.self)(ctx, di, gp)
        var verifier = [UInt8](repeating: 0, count: 512)
        let rc = sym("ccsrp_generate_verifier", GenVerifier.self)(ctx, "", password.count, password, salt.count, salt, &verifier)
        guard rc == 0 else { throw NSError(domain: "cc", code: Int(rc)) }
        let rng = sym("ccrng", Rng.self)(nil)
        var B = [UInt8](repeating: 0, count: 512)
        let rc2 = sym("ccsrp_server_generate_public_key", ServerPub.self)(ctx, rng, verifier, &B)
        guard rc2 == 0 else { throw NSError(domain: "cc", code: Int(rc2)) }
        return Server(ctx: ctx, B: B)
    }

    func verify(server: Server, A: [UInt8], M1: [UInt8], salt: [UInt8]) -> [UInt8]? {
        guard sym("ccsrp_server_compute_session", ServerCompute.self)(server.ctx, "", salt.count, salt, A) == 0 else { return nil }
        var hamk = [UInt8](repeating: 0, count: 64)
        guard sym("ccsrp_server_verify_session", ServerVerify.self)(server.ctx, M1, &hamk) else { return nil }
        return hamk
    }

    func sessionKey(_ server: Server) -> [UInt8] {
        var n = 0
        let p = sym("ccsrp_get_session_key", SessionKey.self)(server.ctx, &n)
        return Array(UnsafeRawBufferPointer(start: p, count: n))
    }
}
