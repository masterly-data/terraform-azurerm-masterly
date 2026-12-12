### Security

- The front environment's subnet (`snet-front`, on a network the module builds) admits callers on
  TCP 80, 443, 31080 and 31443 only while ca-frontend and ca-edge run there
  (`frontend_environment` and `edge_environment = "front"`). Before that move the front
  environment holds no app, and `ingress_allowed_cidrs`, a restriction on each app, does not
  narrow it, so on a public install its address was open to the whole internet; its group now
  admits only the Container Apps platform's own traffic. The apply that moves the apps adds the
  rule. An install whose apps already run in the front environment, and an injected network, plan
  no change. On an install that has not moved, the plan updates `nsg-<name_prefix>-front` in
  place, and nothing that runs changes.
