# Fixture: a host record that omits `system`. The option schema defaults it to
# x86_64-linux, so the discovered record must carry the default without the file
# restating it.
{hostLib, ...}: {
  users.josh = {};
}
