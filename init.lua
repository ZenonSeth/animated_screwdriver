-- animated_screwdriver/init.lua
-- Based on Minetest Game's screwdriver mod
-- (RealBadAngel, Maciej Kasatkin and Minetest Game contributors, LGPLv2.1+)

animated_screwdriver = {}

----------------------------------------------------------------
-- Helpers
----------------------------------------------------------------

local S = core.get_translator("animated_screwdriver")

-- The rotation animation uses the entity visual = "node" (Luanti 5.12+).
-- mod.conf can't enforce a minimum engine version, so warn instead.
do
	local version_string = core.get_version().string
	local major, minor = version_string:match("^(%d+)%.(%d+)")
	major, minor = tonumber(major), tonumber(minor)
	if not (major and minor) or major < 5 or (major == 5 and minor < 12) then
		core.log("warning", "[animated_screwdriver] Requires Luanti 5.12 or newer detected "..version_string.."")
	end
end

animated_screwdriver.ROTATE_FACE = 1
animated_screwdriver.ROTATE_AXIS = 2

-- How long the rotation animation takes, in seconds.
animated_screwdriver.animation_time = tonumber(core.settings:get("animated_screwdriver_animation_time")) or 0.4

-- How long to keep the entity around after the real node is swapped back in
-- in attempting to reduce the flickering
local entity_remove_delay = 0.05

animated_screwdriver.disallow = function(pos, node, user, mode, new_param2)
	return false
end
animated_screwdriver.rotate_simple = function(pos, node, user, mode, new_param2)
	if mode ~= animated_screwdriver.ROTATE_FACE then
		return false
	end
end

-- For attached wallmounted nodes: returns true if rotation is valid
-- simplified version of minetest:builtin/game/falling.lua#L148.
local function check_attached_node(pos, rotation)
	local d = core.wallmounted_to_dir(rotation)
	local p2 = vector.add(pos, d)
	local n = core.get_node(p2).name
	local def2 = core.registered_nodes[n]
	if def2 and not def2.walkable then
		return false
	end
	return true
end

animated_screwdriver.rotate = {}

local facedir_tbl = {
	[animated_screwdriver.ROTATE_FACE] = {
		[0] = 1, [1] = 2, [2] = 3, [3] = 0,
		[4] = 5, [5] = 6, [6] = 7, [7] = 4,
		[8] = 9, [9] = 10, [10] = 11, [11] = 8,
		[12] = 13, [13] = 14, [14] = 15, [15] = 12,
		[16] = 17, [17] = 18, [18] = 19, [19] = 16,
		[20] = 21, [21] = 22, [22] = 23, [23] = 20,
	},
	[animated_screwdriver.ROTATE_AXIS] = {
		[0] = 4, [1] = 4, [2] = 4, [3] = 4,
		[4] = 8, [5] = 8, [6] = 8, [7] = 8,
		[8] = 12, [9] = 12, [10] = 12, [11] = 12,
		[12] = 16, [13] = 16, [14] = 16, [15] = 16,
		[16] = 20, [17] = 20, [18] = 20, [19] = 20,
		[20] = 0, [21] = 0, [22] = 0, [23] = 0,
	},
}

animated_screwdriver.rotate.facedir = function(pos, node, mode)
	local rotation = node.param2 % 32 -- get first 5 bits
	local other = node.param2 - rotation
	rotation = facedir_tbl[mode][rotation] or 0
	return rotation + other
end

animated_screwdriver.rotate.colorfacedir = animated_screwdriver.rotate.facedir

animated_screwdriver.rotate["4dir"] = function(pos, node, mode)
	if mode ~= animated_screwdriver.ROTATE_FACE then
		-- Can only rotate 4dir nodes in face mode
		return nil
	end
	local rotation = node.param2 % 4 -- get first 2 bits
	local other = node.param2 - rotation
	rotation = (rotation + 1) % 4
	return rotation + other
end

animated_screwdriver.rotate["color4dir"] = animated_screwdriver.rotate["4dir"]

local wallmounted_tbl = {
	[animated_screwdriver.ROTATE_FACE] = {[2] = 5, [3] = 4, [4] = 2, [5] = 3, [1] = 0, [0] = 1},
	[animated_screwdriver.ROTATE_AXIS] = {[2] = 5, [3] = 4, [4] = 2, [5] = 1, [1] = 0, [0] = 3}
}

animated_screwdriver.rotate.wallmounted = function(pos, node, mode)
	local rotation = node.param2 % 8 -- get first 3 bits
	local other = node.param2 - rotation
	rotation = wallmounted_tbl[mode][rotation] or 0
	if core.get_item_group(node.name, "attached_node") ~= 0 then
		-- find an acceptable orientation
		for i = 1, 5 do
			if not check_attached_node(pos, rotation) then
				rotation = wallmounted_tbl[mode][rotation] or 0
			else
				break
			end
		end
	end
	return rotation + other
end

animated_screwdriver.rotate.colorwallmounted = animated_screwdriver.rotate.wallmounted

-- Facedir/4dir orientation as {front, up} direction vectors, matching the
-- engine's rotateMeshBy6dFacedir (src/client/mesh.cpp), so the entity used
-- for the rotation animation lines up with how the node itself is rendered.
local axisdir_up = {
	[0] = vector.new(0, 1, 0),
	[1] = vector.new(0, 0, 1),
	[2] = vector.new(0, 0, -1),
	[3] = vector.new(1, 0, 0),
	[4] = vector.new(-1, 0, 0),
	[5] = vector.new(0, -1, 0),
}

-- paramtype2s whose orientation this mod knows how to interpolate for the
-- rotation animation. Others still rotate, just without the animation.
local animatable_paramtype2 = {
	facedir = true,
	colorfacedir = true,
}

-- facedir/colorfacedir store orientation in the lower 5 bits
-- android for colorfacedir a palette color index in the upper bits.
local function normalize_facedir(param2)
	return (param2 % 32) % 24
end

-- param2 with the orientation bits zeroed but any color bits kept, so the
-- entity's baked mesh is unrotated (rotation 0) and object:set_rotation can
-- be used for the entire visible rotation without compounding with it.
local function strip_orientation(param2)
	return param2 - (param2 % 32)
end

local function facedir_to_rotation(facedir)
	local front = core.facedir_to_dir(facedir)
	local up = axisdir_up[math.floor(facedir / 4)]
	return vector.dir_to_rotation(front, up)
end

-- Shortest-path angle difference in radians, wrapped to [-pi, pi].
local function angle_delta(from_a, to_a)
	return (to_a - from_a + math.pi) % (2 * math.pi) - math.pi
end

-- Signed angle (radians) a such that vector.rotate_around_axis(v1, axis, a)
-- lands on v2. v1 and v2 must both be perpendicular to axis.
-- vector.rotate_around_axis uses cross(v, axis), the negative of the
-- textbook Rodrigues cross(axis, v), so this matches that sign (cross(v2, v1)).
local function signed_angle_around_axis(v1, v2, axis)
	local sin_a = vector.dot(vector.cross(v2, v1), axis)
	local cos_a = vector.dot(v1, v2)
	return math.atan2(sin_a, cos_a)
end

-- Builds the rot_data table (see animate_swap below) for rotating a node
-- with the given paramtype2 from from_param2 to to_param2. Returns nil if
-- paramtype2 isn't one this mod knows how to animate.
local function facedir_rot_data(paramtype2, from_param2, to_param2)
	if not animatable_paramtype2[paramtype2] then
		return nil
	end

	local from_facedir = normalize_facedir(from_param2)
	local to_facedir = normalize_facedir(to_param2)
	local rot_data = {
		from_rot = facedir_to_rotation(from_facedir),
		to_rot = facedir_to_rotation(to_facedir),
	}

	-- Same axisdir group before and after ("rotate face"): a pure spin
	-- around that group's constant up axis, animated as such. Different
	-- axisdir groups ("rotate axis") keep the Euler-angle lerp, since
	-- there isn't a single constant axis to spin around in general.
	if math.floor(from_facedir / 4) == math.floor(to_facedir / 4) then
		rot_data.spin_axis = axisdir_up[math.floor(from_facedir / 4)]
		rot_data.spin_front = core.facedir_to_dir(from_facedir)
		rot_data.spin_angle = signed_angle_around_axis(
				rot_data.spin_front, core.facedir_to_dir(to_facedir), rot_data.spin_axis)
	end

	return rot_data
end

----------------------------------------------------------------
-- Public API
----------------------------------------------------------------

local function animations_disabled_for(player)
	return player ~= nil and player:get_meta():get_int("rotations_disabled") == 1
end

-- Does the swap-to-placeholder -> spinning entity -> swap-to-new_node chain:
-- the node currently at pos gets swapped to "animated_screwdriver:placeholder"
-- for the duration of the animation, with its metadata and node timer
-- carried across to new_node once the entity finishes.
--
-- rot_data supplies the entity's start/end object rotation in radians:
-- {
--   from_rot = vector,  -- Mandatory. Rotation at the start of the animation.
--   to_rot = vector,    -- Mandatory. Rotation at the end of the animation.
--   spin_axis = vector,  -- Optional. World axis to spin around.
--   spin_front = vector, -- Optional. "Front" vector at the start of the spin,
--                        -- perpendicular to spin_axis.
--   spin_angle = number, -- Optional. Signed radians to spin spin_front by
--                        -- around spin_axis (see signed_angle_around_axis).
-- }
-- spin_axis/spin_front/spin_angle, if all three are given, animate as a
-- single rotation around a constant world axis instead of independently
-- interpolating from_rot/to_rot's x/y/z - only correct if the motion really
-- is such a single-axis spin.
--
-- Returns true if the animation entity was started, false if the node was
-- swapped in immediately instead
function animated_screwdriver.animate_swap(pos, new_node, rot_data)
	local timer = core.get_node_timer(pos)
	local timer_timeout, timer_elapsed
	if timer:is_started() then
		timer_timeout, timer_elapsed = timer:get_timeout(), timer:get_elapsed()
		timer:stop()
	end

	core.swap_node(pos, {name = "animated_screwdriver:placeholder"})

	local data = {
		pos = pos,
		new_node = new_node,
		timer_timeout = timer_timeout,
		timer_elapsed = timer_elapsed,
	}
	for k, v in pairs(rot_data) do
		data[k] = v
	end

	local obj = core.add_entity(pos, "animated_screwdriver:rotating_node", core.serialize(data))
	if obj then
		return true
	end

	-- Entity failed to spawn (eg. area unloaded); fall back to an instant swap.
	core.swap_node(pos, new_node)
	if timer_timeout then
		timer:set(timer_timeout, timer_elapsed)
	end
	core.check_for_falling(pos)
	local ndef = core.registered_nodes[new_node.name]
	if ndef and ndef.after_rotate then
		ndef.after_rotate(vector.new(pos))
	end
	return false
end

-- Rotates the facedir/colorfacedir node currently at pos to new_param2,
-- animated via animate_swap() where supported. 
-- `player` is optional: if given the "/animate_rotations off" preference is respected.
-- Returns true if the animation entity was started, false if the node was insta-swapped
function animated_screwdriver.animate_rotation(pos, new_param2, player)
	local node = core.get_node(pos)
	local ndef = core.registered_nodes[node.name]
	local new_node = {name = node.name, param1 = node.param1, param2 = new_param2}
	local rot_data = ndef and not animations_disabled_for(player)
			and facedir_rot_data(ndef.paramtype2, node.param2, new_param2)

	if not rot_data then
		core.swap_node(pos, new_node)
		core.check_for_falling(pos)
		if ndef and ndef.after_rotate then
			ndef.after_rotate(vector.new(pos))
		end
		return false
	end

	return animated_screwdriver.animate_swap(pos, new_node, rot_data)
end

----------------------------------------------------------------
-- Registration / overrides
----------------------------------------------------------------

-- Stands in for the real node while it is an entity mid-animation
core.register_node("animated_screwdriver:placeholder", {
	drawtype = "airlike",
	paramtype = "light",
	sunlight_propagates = true,
	walkable = true,
	pointable = false,
	diggable = false,
	buildable_to = false,
	floodable = false,
	drop = "",
	groups = {not_in_creative_inventory = 1},
})

core.register_entity("animated_screwdriver:rotating_node", {
	initial_properties = {
		visual = "node",
		physical = false,
		pointable = false,
		collide_with_objects = false,
		static_save = false,
		glow = -1,
	},

	-- Setup happens here rather than after core.add_entity() returns, so
	-- the entity's node/rotation are part of its very first state sent to
	-- clients instead of a visible follow-up update.
	on_activate = function(self, staticdata)
		if staticdata == "" then
			self.object:remove()
			return
		end

		local data = core.deserialize(staticdata)
		self._pos = data.pos
		self._new_node = data.new_node
		self._spin_axis = data.spin_axis
		self._spin_front = data.spin_front
		self._spin_angle = data.spin_angle
		self._from_rot = data.from_rot
		self._to_rot = data.to_rot
		self._timer_timeout = data.timer_timeout
		self._timer_elapsed = data.timer_elapsed
		self._elapsed = 0

		-- Bake the mesh with orientation stripped so the entity's own
		-- rotation below is the only source of the visible orientation,
		-- instead of compounding with a baked-in one.
		self.object:set_properties({node = {
			name = data.new_node.name,
			param1 = data.new_node.param1,
			param2 = strip_orientation(data.new_node.param2),
		}})
		self.object:set_rotation(data.from_rot)
	end,

	on_step = function(self, dtime)
		if self._finishing then
			return
		end

		self._elapsed = self._elapsed + dtime
		local t = math.min(self._elapsed / animated_screwdriver.animation_time, 1)

		if self._spin_axis then
			-- Same axisdir before and after:
			-- this is always a single rotation around a constant world axis, so
			-- rotate the front vector around it directly instead of lerping
			-- Euler angles, which only follows this path when that axis
			-- happens to be world Y.
			local front = vector.rotate_around_axis(self._spin_front, self._spin_axis, self._spin_angle * t)
			self.object:set_rotation(vector.dir_to_rotation(front, self._spin_axis))
		else
			self.object:set_rotation({
				x = self._from_rot.x + angle_delta(self._from_rot.x, self._to_rot.x) * t,
				y = self._from_rot.y + angle_delta(self._from_rot.y, self._to_rot.y) * t,
				z = self._from_rot.z + angle_delta(self._from_rot.z, self._to_rot.z) * t,
			})
		end

		if t >= 1 then
			self._finishing = true

			core.swap_node(self._pos, self._new_node)
			if self._timer_timeout then
				core.get_node_timer(self._pos):set(self._timer_timeout, self._timer_elapsed)
			end
			core.check_for_falling(self._pos)
			local ndef = core.registered_nodes[self._new_node.name]
			if ndef and ndef.after_rotate then
				ndef.after_rotate(vector.new(self._pos))
			end

			-- Remove the entity slightly after the node swap to reduce flickering
			local obj = self.object
			core.after(entity_remove_delay, function()
				if obj:get_luaentity() then
					obj:remove()
				end
			end)
		end
	end,
})

-- Handles rotation
animated_screwdriver.handler = function(itemstack, user, pointed_thing, mode, uses)
	if pointed_thing.type ~= "node" then
		return
	end

	local pos = pointed_thing.under
	local player_name = user and user:get_player_name() or ""

	if core.is_protected(pos, player_name) then
		core.record_protection_violation(pos, player_name)
		return
	end

	local node = core.get_node(pos)
	local ndef = core.registered_nodes[node.name]
	if not ndef then
		return itemstack
	end
	-- can we rotate this paramtype2?
	local fn = animated_screwdriver.rotate[ndef.paramtype2]
	if not fn and not ndef.on_rotate then
		return itemstack
	end

	local should_rotate = true
	local new_param2
	if fn then
		new_param2 = fn(pos, node, mode)
		if not new_param2 then
			-- rotation refused
			return itemstack
		end
	else
		new_param2 = node.param2
	end

	-- Node provides a handler, so let the handler decide instead if the node can be rotated
	if ndef.on_rotate then
		-- Copy pos and node because callback can modify it
		local result = ndef.on_rotate(vector.new(pos),
				{name = node.name, param1 = node.param1, param2 = node.param2},
				user, mode, new_param2)
		if result == false then -- Disallow rotation
			return itemstack
		elseif result == true then
			should_rotate = false

			-- The node's own on_rotate already performed the rotation itself,
			-- *glares at pipeworks*, so animate it retroactively instead of
			-- skipping the animation entirely.
			local final_node = core.get_node(pos)
			if final_node.name == node.name then
				local rot_data = facedir_rot_data(ndef.paramtype2, node.param2, final_node.param2)
				if rot_data and not animations_disabled_for(user) then
					animated_screwdriver.animate_swap(pos, final_node, rot_data)
				end
			end
		end
	elseif ndef.on_rotate == false then
		return itemstack
	elseif ndef.can_dig and not ndef.can_dig(pos, user) then
		return itemstack
	end

	if should_rotate and new_param2 ~= node.param2 then
		animated_screwdriver.animate_rotation(pos, new_param2, user)
	end

	if not core.is_creative_enabled(player_name) then
		itemstack:add_wear_by_uses(uses or 200)
	end

	return itemstack
end

local function on_use(itemstack, user, pointed_thing)
	animated_screwdriver.handler(itemstack, user, pointed_thing, animated_screwdriver.ROTATE_FACE, 200)
	return itemstack
end

local function on_place(itemstack, user, pointed_thing)
	animated_screwdriver.handler(itemstack, user, pointed_thing, animated_screwdriver.ROTATE_AXIS, 200)
	return itemstack
end

if core.registered_items["screwdriver:screwdriver"] then
	-- Reuse the existing screwdriver tool/craft so players don't need to
	-- craft a separate one; just swap its behavior for the animated version.
	core.override_item("screwdriver:screwdriver", {
		on_use = on_use,
		on_place = on_place,
	})
elseif core.settings:get_bool("animated_screwdriver_register_tool", true) then
	core.register_tool("animated_screwdriver:screwdriver", {
		description = S("Animated Screwdriver") .. "\n" .. S("(left-click rotates face, right-click rotates axis)"),
		inventory_image = "animated_screwdriver.png",
		groups = {tool = 1},
		on_use = on_use,
		on_place = on_place,
	})

	-- "default" and "mcl_core" are the only games this fallback is realistically needed for,
	-- since both of those already register "screwdriver:screwdriver" and take the override branch above
	local craft_ingot = core.registered_items["default:steel_ingot"] and "default:steel_ingot"
			or core.registered_items["mcl_core:iron_ingot"] and "mcl_core:iron_ingot"
	if craft_ingot then
		core.register_craft({
			output = "animated_screwdriver:screwdriver",
			recipe = {
				{craft_ingot},
				{"group:stick"}
			}
		})
	end
end

local enable_params = {on = true, ["1"] = true}
local disable_params = {off = true, ["0"] = true}

core.register_chatcommand("animate_rotations", {
	params = "on | off | 0 | 1",
	description = S("Enable or disable the screwdriver rotation animation for yourself"),
	func = function(name, param)
		param = param:trim():lower()
		local player = core.get_player_by_name(name)
		if not player then
			return false
		end

		local meta = player:get_meta()
		if enable_params[param] then
			-- Absence of the field means enabled, so clear it rather than
			-- storing a redundant "0".
			meta:set_string("rotations_disabled", "")
			return true, S("Screwdriver rotation animations enabled.")
		elseif disable_params[param] then
			meta:set_string("rotations_disabled", "1")
			return true, S("Screwdriver rotation animations disabled.")
		end

		return false, S("Usage: /animate_rotations on | off | 0 | 1")
	end,
})
