# tabletop-club
# Copyright (c) 2020-2027 Benjamin 'drwhut' Beddows.
# Copyright (c) 2021-2027 Tabletop Club contributors (see game/CREDITS.tres).
#
# Permission is hereby granted, free of charge, to any person obtaining a copy
# of this software and associated documentation files (the "Software"), to deal
# in the Software without restriction, including without limitation the rights
# to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
# copies of the Software, and to permit persons to whom the Software is
# furnished to do so, subject to the following conditions:
#
# The above copyright notice and this permission notice shall be included in all
# copies or substantial portions of the Software.
#
# THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
# IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
# FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
# AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
# LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
# OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
# SOFTWARE.

class_name RigidBody3DSync
extends RigidBody3D

## A version of [RigidBody3D] that synchronises its position and velocity from
## the server to all clients.


## The server's [SyncState] as stored locally on the client.
var _sync_state_client := SyncState.STATE_MOVING

## The latest position and velocity data sent by the server.
##
## x = Position, y = Linear Velocity, z = Angular Velocity.
var _server_state_pos_and_vecs: Basis

## The latest rotation data sent by the server.
var _server_state_rot: Quaternion

## If true, the client needs to update the body with the server's latest state.
var _update_server_state_flag := false


## The possible states that a [RigidBody3D] can be in.
enum SyncState {
	## When the [RigidBody3D] is being controlled by the physics engine.
	STATE_MOVING,
	
	## When the [RigidBody3D] is sleeping, in that it is stationary until
	## something else collides with it.
	STATE_SLEEPING,
	
	## When the [RigidBody3D] has been frozen, in that it is now static and
	## will not move until it is unfrozen.
	STATE_FROZEN
}


## Get the [SyncState] of the body.
func get_sync_state() -> SyncState:
	if multiplayer.is_server():
		return _get_sync_state_direct()
	else:
		return _sync_state_client


## Set the [SyncState] of the body as the server.
##
## This will ensure the [RigidBody3D] properties are set correctly, and will
## inform the clients of the change.
func set_sync_state_server(new_sync_state: SyncState) -> void:
	if not multiplayer.is_server():
		push_warning("Server function being called on client")
		return
	
	match new_sync_state:
		SyncState.STATE_MOVING:
			sleeping = false
			freeze = false
		SyncState.STATE_SLEEPING:
			sleeping = true
			freeze = false
		SyncState.STATE_FROZEN:
			sleeping = false
			freeze = true
	
	_server_send_new_sync_state(new_sync_state)


## Set the [SyncState] of the body as the client.
##
## This is called by the server to inform the client of a change of state.
## [param new_pos_and_vecs] and [param new_rot] are used to ensure that the
## client has the exact same position and rotation for the body if it is about
## to be slept or frozen. For the format of [param new_pos_and_vecs], see
## [member ss].
@rpc("authority", "call_remote", "reliable")
func set_sync_state_client(new_sync_state: SyncState, new_pos_and_vecs: Basis, new_rot: Quaternion) -> void:
	if multiplayer.is_server():
		push_warning("Client function being called on server")
		return
	
	_sync_state_client = new_sync_state
	
	# If the body is being slept or frozen, we need to set the position and
	# rotation during _integrate_forces, so we'll wait to freeze the piece
	# until after that has happened. It will know to do so by looking at
	# _sync_state_client.
	if new_sync_state == SyncState.STATE_MOVING:
		freeze = false
	
	_server_state_pos_and_vecs = new_pos_and_vecs
	_server_state_rot = new_rot
	_update_server_state_flag = true

## Request the server to freeze or unfreeze the [RigidBody3D].
@rpc("any_peer", "call_local", "reliable")
func request_set_frozen(is_frozen: bool) -> void:
	# TODO: Check if an error appears if calling this from client.
	var new_sync_state := SyncState.STATE_FROZEN if is_frozen else SyncState.STATE_MOVING
	set_sync_state_server(new_sync_state) # Will rpc to clients for us.


## Called by the server when it is updating the client with the latest physics
## data.
##
## The data is sent in two parts: [param new_pos_and_vecs], which is a [Basis]
## where the x-axis is the position of the body, the y-axis is the linear
## velocity, and the z-axis is the angular velocity. The rotation of the body
## is sent separately in [param new_rot] as a [Quaternion].
@rpc("authority", "call_remote", "unreliable_ordered")
func update_physics_state(new_pos_and_vecs: Basis, new_rot: Quaternion) -> void:
	_server_state_pos_and_vecs = new_pos_and_vecs
	_server_state_rot = new_rot
	_update_server_state_flag = true


func _ready():
	if multiplayer.is_server():
		# The server will need to report to the clients when a body has started
		# or stopped sleeping.
		sleeping_state_changed.connect(_on_sleeping_state_changed)
		
		# If the body's state was changed prior to being added to the scene
		# tree, the client will initially have the wrong sync state (as it
		# defaults to moving), so if it differs from the default, send the
		# correct state to the client.
		var initial_sync_state := _get_sync_state_direct()
		if initial_sync_state != SyncState.STATE_MOVING:
			_server_send_new_sync_state(initial_sync_state)
	else:
		# Disable sleeping client-side, as on clients, bodies will only ever
		# be moving, or frozen (to simulate sleeping).
		can_sleep = false
		
		# Disable in-built forces like gravity, and only let the server tell
		# us what happens to the body.
		custom_integrator = true


# If the body is moving server-side, send the position and velocity data to the
# clients.
# TODO: If there are too many bodies in the scene, implement a way to reduce the
# refresh rate.
func _physics_process(_delta: float) -> void:
	if not multiplayer.is_server():
		return
	
	if sleeping or freeze:
		return
	
	var new_pos_and_vecs := Basis(position, linear_velocity, angular_velocity)
	var new_rot := transform.basis.get_rotation_quaternion()
	update_physics_state.rpc(new_pos_and_vecs, new_rot)


func _integrate_forces(state: PhysicsDirectBodyState3D) -> void:
	if multiplayer.is_server():
		# There may be subclasses that want to enact forces on the body, this
		# function is how that is achieved.
		_server_custom_integrate_forces(state)
	elif _update_server_state_flag:
		# TODO: Do we need to do interpolation here e.g. when the physics frame
		# rate or server update rate is lowered?
		var rot_as_basis := Basis(_server_state_rot)
		state.transform = Transform3D(rot_as_basis, _server_state_pos_and_vecs.x)
		state.linear_velocity = _server_state_pos_and_vecs.y
		state.angular_velocity = _server_state_pos_and_vecs.z
		_update_server_state_flag = false
		
		# If the server has updated the SyncState to either sleeping or frozen,
		# we need to freeze the client-side body straight after setting the
		# position and velocity.
		match _sync_state_client:
			SyncState.STATE_SLEEPING:
				freeze = true
			SyncState.STATE_FROZEN:
				freeze = true


## A virtual function for enacting custom forces on the body server-side.
##
## This is required so that subclasses do not override [member _integrate_forces]
## which contains crucial syncing logic.
func _server_custom_integrate_forces(_state: PhysicsDirectBodyState3D) -> void:
	pass


## Get the direct state of the [RigidBody3D], ignoring any client or server
## proxy values.
##
## This should only be used by the server, as the client may use e.g. the
## freeze functionality to simulate a body sleeping on the server.
func _get_sync_state_direct() -> SyncState:
	if freeze:
		return SyncState.STATE_FROZEN
	elif sleeping:
		return SyncState.STATE_SLEEPING
	else:
		return SyncState.STATE_MOVING


## Send an RPC to clients to inform them of the new [SyncState] from the server.
func _server_send_new_sync_state(new_sync_state: SyncState) -> void:
	var new_pos_and_vecs := Basis(position, linear_velocity, angular_velocity)
	var new_rot := transform.basis.get_rotation_quaternion()
	set_sync_state_client.rpc(new_sync_state, new_pos_and_vecs, new_rot)


# NOTE: This is only called on the server - sleeping is disabled for clients.
func _on_sleeping_state_changed() -> void:
	var new_sync_state := SyncState.STATE_SLEEPING if sleeping else SyncState.STATE_MOVING
	_server_send_new_sync_state(new_sync_state)
