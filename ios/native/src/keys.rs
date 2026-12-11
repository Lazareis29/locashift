// Keys for LocaShift's on-device WireGuard loopback.
// Traffic on this tunnel never leaves the iPhone (the endpoint is 127.0.0.1),
// so these keys only pair the WireGuard app with LocaShift on the same phone.
pub const SERVER_PRIVATE: &str = "eN1gPRTBmgRq+UAhFNHSvaJBP6fdutjCQAhz+9V/tmo=";
pub const CLIENT_PUBLIC: &str = "Q/oXfABKbSPkKEikwvVFXLfqyXzB9HHJrnFvlSgAbR8=";
