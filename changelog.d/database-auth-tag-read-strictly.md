### Security

- With `database_auth` unset, the starter server's `masterly-auth` tag is now read strictly, as
  the cache's is: any value other than `"entra"`, which this module writes, is read as
  `"password"`. Before, an unexpected value (a changed case, for example) turned password
  authentication on and Microsoft Entra authentication off at the next apply, and removed the
  server's Entra administrators, and in `mode = "production"` it did so without the refusal that
  asks for an explicit `database_auth`. A production plan now stops with that refusal; set
  `database_auth` to `"entra"` or `"password"`. In `mode = "demo"` the server stays on its
  password, as before, and the next apply records `"password"` in the tag. An install whose
  server carries the tag this module wrote plans no change.
