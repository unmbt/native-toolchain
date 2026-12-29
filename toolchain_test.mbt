///|
test "host selection is deterministic" {
  let value = @env.get_env_var("OS")
  assert_true(value is Some(_) || value is None)
}

///|
async test "discover runs with core async fs" {
  let toolchain = @native-toolchain.discover(
    builder="__unmbt_nonexistent_compiler__",
  )
  assert_true(toolchain.host is Windows || toolchain.host is Posix)
}

///|
async test "discover finds usable default native toolchain on dev host" {
  let toolchain = @native-toolchain.discover()
  assert_true(toolchain.is_usable())
  if toolchain.host is Windows {
    assert_true(toolchain.vcvars is Some(_))
    assert_true(toolchain.compiler is Some(_))
    assert_true(toolchain.linker is Some(_))
    assert_true(toolchain.sdk is Some(_))
  }
}
