### Security

- With `redis_auth` unset, the cache's `masterly-auth` tag is now read strictly: any value other
  than `"entra"`, which this module writes, is read as `"key"`. Before, an unexpected value (a
  changed case, for example) turned access-key authentication on at the next apply, and in
  `mode = "production"` it did so without the refusal that asks for an explicit `redis_auth`. A
  production plan now stops with that refusal; set `redis_auth` to `"entra"` or `"key"`. In
  `mode = "demo"` the cache stays on its key, as before, and the next apply records `"key"` in
  the tag. An install whose cache carries the tag this module wrote plans no change.
