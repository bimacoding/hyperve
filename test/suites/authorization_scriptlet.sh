test_authorization_scriptlet() {
    hyperve config set core.https_address "${HYPERVE_ADDR}"
    ensure_has_localhost_remote "${HYPERVE_ADDR}"
    ensure_import_testimage

    hyperve config set authorization.client.oidc=scriptlet

    # Check only valid scriptlets are accepted.
    ! hyperve config set authorization.scriptlet=foo || false

    # Prevent user1 from doing anything, except viewing the server
    cat << EOF | hyperve config set authorization.scriptlet=-
def authorize(details, object, entitlement):
  if details.Username == 'user1':
    return object == 'server:hyperve' and entitlement == 'can_view'
  return True
EOF

    # Run OIDC server.
    spawn_oidc
    set_oidc user1

    hyperve config set "oidc.issuer=http://127.0.0.1:$(cat "${TEST_DIR}/oidc.port")/"
    hyperve config set "oidc.client.id=device"

    BROWSER=curl hyperve remote add --accept-certificate oidc-authorization-scriptlet "${HYPERVE_ADDR}" --auth-type oidc
    [ "$(hyperve info oidc-authorization-scriptlet: | grep ^auth_user_name | sed "s/.*: //g")" = "user1" ]

    # user1 can’t see anything yet
    [ "$(hyperve project list oidc-authorization-scriptlet: -f csv | wc -l)" = 0 ]
    [ "$(hyperve list oidc-authorization-scriptlet: -f csv | wc -l)" = 0 ]

    # Let’s fix that
    cat << EOF | hyperve config set authorization.scriptlet=-
def authorize(details, object, entitlement):
  if details.Username == 'user1':
    return object in ['server:hyperve', 'project:default'] and entitlement == 'can_view'
  return True
EOF

    # user1 can see the project but not create an instance
    [ "$(hyperve project list oidc-authorization-scriptlet: -f csv | wc -l)" = 1 ]
    [ "$(hyperve list oidc-authorization-scriptlet: -f csv | wc -l)" = 0 ]
    ! hyperve init oidc-authorization-scriptlet:testimage oidc-authorization-scriptlet:c1

    # Let’s fix that
    cat << EOF | hyperve config set authorization.scriptlet=-
def authorize(details, object, entitlement):
  if details.Username == 'user1':
    if (object in ['server:hyperve', 'image_alias:default/testimage'] or object.startswith('image:default/') or object.startswith('instance:default/')):
      return entitlement == 'can_view'
    elif object == 'project:default':
      return entitlement in ['can_view', 'can_create_instances', 'can_view_events']
    return False
  return True
EOF

    # user1 can create an instance, but not interact with it
    hyperve init oidc-authorization-scriptlet:testimage oidc-authorization-scriptlet:c1
    [ "$(hyperve list oidc-authorization-scriptlet: -f csv | wc -l)" = 1 ]
    ! hyperve exec oidc-authorization-scriptlet:c1 -- ls -al

    # Let’s fix that
    cat << EOF | hyperve config set authorization.scriptlet=-
def authorize(details, object, entitlement):
  if details.Username == 'user1':
    if object == 'instance:default/c1':
      return entitlement in ['can_view', 'can_update_state', 'can_exec']
    elif (object in ['server:hyperve', 'image_alias:default/testimage'] or object.startswith('image:default/') or object.startswith('instance:default/')):
      return entitlement == 'can_view'
    elif object == 'project:default':
      return entitlement in ['can_view', 'can_create_instances', 'can_view_events']
    return False
  return True
EOF

    # user1 can execute commands on c1 but cannot do anything outside of the default project
    hyperve start oidc-authorization-scriptlet:c1
    hyperve exec oidc-authorization-scriptlet:c1 -- ls -al
    ! hyperve project create oidc-authorization-scriptlet:p1

    # user1 doesn't get the sensitive config keys of c1
    hyperve config set c1 user.secret=foo boot.autostart=false
    [ "$(hyperve config get oidc-authorization-scriptlet:c1 boot.autostart)" = "false" ]
    [ "$(hyperve config get oidc-authorization-scriptlet:c1 user.secret)" = "" ]
    ! hyperve query "oidc-authorization-scriptlet:/1.0/instances?recursion=1" | grep -F user.secret || false

    # Let’s fix that
    cat << EOF | hyperve config set authorization.scriptlet=-
def authorize(details, object, entitlement):
  if details.Username == 'user1':
    if object == 'instance:default/c1':
      return entitlement in ['can_view', 'can_view_sensitive', 'can_update_state', 'can_exec']
    elif object == 'server:hyperve':
      return entitlement in ['can_view', 'can_create_projects']
    elif (object == 'image_alias:default/testimage' or object.startswith('image:default/') or object.startswith('instance:default/')):
      return entitlement == 'can_view'
    elif object in ['project:default', 'project:p1']:
      return entitlement in ['can_view', 'can_create_instances', 'can_view_events']
    return False
  return True
EOF

    hyperve project create oidc-authorization-scriptlet:p1
    [ "$(hyperve project list oidc-authorization-scriptlet: -f csv | wc -l)" = 2 ]

    # user1 now gets the sensitive config keys of c1
    [ "$(hyperve config get oidc-authorization-scriptlet:c1 user.secret)" = "foo" ]

    # Let’s now test the two optional scriptlet functions
    cat << EOF | hyperve config set authorization.scriptlet=-
def authorize(details, object, entitlement):
  return True

def get_project_access(project_name):
  if project_name == 'default':
    return ['foo', 'bar']
  return ['foo']

def get_instance_access(project_name, instance_name):
  if project_name == 'default' and instance_name == 'c1':
    return ['foo', 'bar']
  return ['foo']
EOF

    # The local TLS client is listed on top of the scriptlet entries.
    [ "$(hyperve project info default --show-access | wc -l)" = 9 ]
    [ "$(hyperve project info p1 --show-access | wc -l)" = 6 ]
    [ "$(hyperve info c1 --show-access | wc -l)" = 9 ]
    hyperve init testimage c2
    [ "$(hyperve info c2 --show-access | wc -l)" = 6 ]

    # Cleanup.
    hyperve delete c1 --force
    hyperve delete c2 --force
    hyperve project delete p1

    # Unset config keys.
    kill_oidc
    hyperve config unset oidc.issuer
    hyperve config unset oidc.client.id
    hyperve config unset authorization.scriptlet
    hyperve config unset authorization.client.oidc
    hyperve remote remove oidc-authorization-scriptlet
}
