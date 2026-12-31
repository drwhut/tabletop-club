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

class_name RigidBody3DFloat
extends RigidBody3DSync

## A [RigidBody3DSync] with the additional ability to float at a given position
## and rotation.


## The current state of floating for this body.
var _float_state := FloatState.FLOAT_INACTIVE

## The position the body will go to when floating. Only the server uses this.
var _server_target_position := Vector3.ZERO

## The rotation the body will go to when floating. Only the server uses this.
var _server_target_rotation := Quaternion.IDENTITY


## The states in which a [RigidBody3DFloat] can be floating.
enum FloatState {
	## The body is not floating, and is being moved only by the physics engine.
	FLOAT_INACTIVE,
	
	## The body is transitioning from not floating to floating.
	##
	## The body will move towards the target rotation and position, and will
	## not interact with any other bodies in this state. Once it has reached
	## the target position and rotation, it will switch state to
	## [code]FLOAT_ACTIVE[/code].
	FLOAT_TRANSITION_TO_ACTIVE,
	
	## The body is currently floating, and will always move towards to the
	## target position and rotation. It will be able to collide with other
	## (potentially non-floating) bodies in this state.
	FLOAT_ACTIVE,
	
	## The body is transitioning from floating to not floating.
	##
	## The body will move towards the target rotation and position, and will
	## not interact with any other bodies in this state. Once it has reached
	## the target position and rotation, it will switch state to
	## [code]FLOAT_INACTIVE[/code].
	FLOAT_TRANSITION_TO_INACTIVE
}

## Start floating the piece, and send it to the given position and rotation.
func server_set_floating(is_floating: bool, target_position: Vector3, target_rotation: Quaternion) -> void:
	if not multiplayer.is_server():
		push_warning("Calling server function on client")
		return
	
	var new_state := FloatState.FLOAT_TRANSITION_TO_ACTIVE if is_floating \
		else FloatState.FLOAT_TRANSITION_TO_INACTIVE
	
	_server_target_position = target_position
	_server_target_rotation = target_rotation
	
	if new_state == _float_state:
		push_warning("Body is already in correct float state, adjusted target position and rotation only")
		return
	
	# If the piece is currently sleeping, wake it up so we can move it.
	var sync_state := get_sync_state()
	if sync_state == SyncState.STATE_SLEEPING:
		set_sync_state_server(SyncState.STATE_MOVING)
	
	# Frozen physics bodies cannot float.
	elif sync_state == SyncState.STATE_FROZEN:
		push_warning("Cannot change floating state of frozen physics body ", name)
		return
	
	set_float_state.rpc(new_state)


## Get the current [FloatState] of the body.
func get_float_state() -> FloatState:
	return _float_state


## Set the current [FloatState] of the body.
@rpc("authority", "call_local", "reliable")
func set_float_state(new_float_state: FloatState) -> void:
	_float_state = new_float_state
	match new_float_state:
		FloatState.FLOAT_INACTIVE:
			collision_layer = 1
			collision_mask = 1
		FloatState.FLOAT_TRANSITION_TO_ACTIVE:
			collision_layer = 0
			collision_mask = 0
		FloatState.FLOAT_ACTIVE:
			collision_layer = 1
			collision_mask = 1
		FloatState.FLOAT_TRANSITION_TO_INACTIVE:
			collision_layer = 0
			collision_mask = 0
	
	# If we are the server, disable gravity when the body is floating, then
	# reactivate it once it has stopped floating.
	if multiplayer.is_server():
		gravity_scale = 1.0 if new_float_state == FloatState.FLOAT_INACTIVE else 0.0
		print(name, " new float state: ", _float_state)


## If the body is floating, apply custom forces so it goes to the target
## position and rotation.
func _server_custom_integrate_forces(state: PhysicsDirectBodyState3D) -> void:
	if _float_state == FloatState.FLOAT_TRANSITION_TO_ACTIVE or \
		_float_state == FloatState.FLOAT_TRANSITION_TO_INACTIVE:
			# TODO: Assign this value as a constant.
			if _server_target_position.distance_squared_to(state.transform.origin) < 0.01:
				var new_state := FloatState.FLOAT_ACTIVE \
					if _float_state == FloatState.FLOAT_TRANSITION_TO_ACTIVE \
					else FloatState.FLOAT_INACTIVE
				set_float_state.rpc(new_state)
	
	if _float_state == FloatState.FLOAT_INACTIVE:
		return
	
	# TODO: Consider simply teleporting the piece to the target location?
	# Maybe do smooth motion when transitioning?
	# Could potentially use custom_integration in that case...
	var new_velocity := 32.0 * (_server_target_position - state.transform.origin)
	var delta_velocity := new_velocity - state.linear_velocity
	state.apply_central_force(mass * delta_velocity * 60.0)
