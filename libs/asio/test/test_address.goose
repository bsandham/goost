// Addresses and name resolution.
import goost from "../../..";
import goost.net;

fn main() {
    let a, ok = asio::make_address4("127.0.0.1", 8080);
    assert(ok);
    assert(a.ip == 0x7f000001);
    assert(a.port == 8080);

    let b, ok2 = asio::make_address4("10.1.2.3", 9);
    assert(ok2);
    assert(b.ip == 0x0a010203);

    let _, bad = asio::make_address4("256.1.1.1", 9);
    assert(!bad);
    let _, bad2 = asio::make_address4("1.2.3", 9);
    assert(!bad2);
    let _, bad3 = asio::make_address4("1.2.3.4.5", 9);
    assert(!bad3);

    // Endpoint formatting, through the type's format hook.
    var text: u8[>..] = [];
    format(text, a);
    assert(text == "127.0.0.1:8080"[..]);

    // localhost resolves through getaddrinfo (in the package's C shim).
    var eps: asio::Endpoint[>..] = [];
    assert(asio::resolve("localhost", 80, eps) == asio::Err.Ok);
    assert(eps.len > 0);
    assert(eps[0].port == 80);

    // Numeric hosts resolve too, and a nonsense name fails.
    var numeric: asio::Endpoint[>..] = [];
    assert(asio::resolve("127.0.0.1", 443, numeric) == asio::Err.Ok);
    assert(numeric.len >= 1);
    var none: asio::Endpoint[>..] = [];
    assert(asio::resolve("no-such-host.invalid", 80, none) == asio::Err.NameResolution);

    print("address ok");
}
