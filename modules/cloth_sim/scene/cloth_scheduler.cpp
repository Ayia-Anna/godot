/**************************************************************************/
/*  cloth_scheduler.cpp                                                   */
/**************************************************************************/
/*                         This file is part of:                          */
/*                             GODOT ENGINE                               */
/*                        https://godotengine.org                         */
/**************************************************************************/
/* Copyright (c) 2014-present Godot Engine contributors (see AUTHORS.md). */
/* Copyright (c) 2007-2014 Juan Linietsky, Ariel Manzur.                  */
/*                                                                        */
/* Permission is hereby granted, free of charge, to any person obtaining  */
/* a copy of this software and associated documentation files (the        */
/* "Software"), to deal in the Software without restriction, including    */
/* without limitation the rights to use, copy, modify, merge, publish,    */
/* distribute, sublicense, and/or sell copies of the Software, and to     */
/* permit persons to whom the Software is furnished to do so, subject to  */
/* the following conditions:                                              */
/*                                                                        */
/* The above copyright notice and this permission notice shall be         */
/* included in all copies or substantial portions of the Software.        */
/*                                                                        */
/* THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND,        */
/* EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF     */
/* MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. */
/* IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY   */
/* CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT,   */
/* TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE      */
/* SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.                 */
/**************************************************************************/

#include "cloth_mesh_3d.h"
#include "cloth_rig_modifier_3d.h"
#include "cloth_space.h"

#include "core/object/callable_mp.h"
#include "core/os/os.h"
#include "scene/3d/mesh_instance_3d.h"
#include "scene/3d/skeleton_3d.h"
#include "servers/display/display_server.h"
#include "servers/rendering/rendering_server.h"

#include <atomic>
#include <chrono>

using namespace cloth_sim;

namespace {
struct Metrics {
	uint64_t prepare = 0, fused = 0, batch_map = 0, batch_pack = 0;
	uint64_t display_wait = 0, display_dispatches = 0, commit = 0;
	uint64_t sample = 0, wait = 0, solve = 0, contacts = 0, map = 0, upload = 0, bytes = 0, submissions = 0, dispatches = 0;
};
bool profiling = false;
Metrics metrics;
std::atomic<uint64_t> task_time{ 0 }, display_time{ 0 };
uint64_t micros() {
	return std::chrono::duration_cast<std::chrono::microseconds>(std::chrono::steady_clock::now().time_since_epoch()).count();
}
struct TimedTask {
	void (*run)(void *, uint32_t);
	void *context;
	std::atomic<uint64_t> &total;
	static void execute(void *p_data, uint32_t index) {
		const auto &task = *static_cast<TimedTask *>(p_data);
		const uint64_t start = micros();
		task.run(task.context, index);
		task.total.fetch_add(micros() - start, std::memory_order_relaxed);
	}
};
template <bool Display = false>
void dispatch(uint32_t count, void (*run)(void *, uint32_t), void *context) {
	auto *pool = WorkerThreadPool::get_singleton();
	if (pool->get_thread_count() < 2 || count < 2) {
		for (uint32_t i = 0; i < count; ++i) {
			run(context, i);
		}
		return;
	}
	TimedTask timed{ run, context, Display ? display_time : task_time };
	auto group = pool->add_native_group_task(profiling ? TimedTask::execute : run, profiling ? &timed : context, int(count), -1, true, Display ? "Cloth display" : "Cloth solve");
	uint64_t start = profiling ? micros() : 0;
	pool->wait_for_group_task_completion(group);
	if (profiling) {
		if (Display) {
			metrics.display_wait += micros() - start;
			++metrics.display_dispatches;
		} else {
			metrics.wait += micros() - start;
			++metrics.dispatches;
		}
	}
}

template <class T>
T *resolve(ObjectID id) {
	return Object::cast_to<T>(ObjectDB::get_instance(id));
}
} //namespace

struct ClothScheduler {
	using Piece = ClothMesh3D;
	struct Sample {
		ObjectID owner, target, world;
		uint64_t generation = 0, sequence = 0;
		Input input;
		Settings settings;
	};
	struct Frame {
		std::vector<Sample> samples;
		std::vector<SimulationPiece> work;
		std::vector<Settings> saved;
		int mode = Piece::SOLVE_SERIAL;
		bool split = false;
		uint64_t contact_usec = 0;
	};
	static inline std::vector<Frame> queue;
	static inline HashSet<ObjectID> links;
	static constexpr size_t MAX_QUEUE = 128;
	static constexpr int MAX_HISTORY = 4;
	static constexpr int CONTACT_SPLIT_THRESHOLD = 300;

	static Piece *leader(Piece *p) {
		return p && p->group && !p->group->members.is_empty() ? resolve<Piece>(p->group->members[0]) : nullptr;
	}
	static Piece *partner(Piece *p) {
		if (p->sync_mode == 0 || p->collision_partner.is_empty()) {
			return nullptr;
		}
		auto *other = Object::cast_to<Piece>(p->get_node_or_null(p->collision_partner));
		if (!other || other == p || !other->is_inside_tree() || !other->enabled || !other->group) {
			return nullptr;
		}
		return other;
	}
	static bool compatible(Piece *a, Piece *b) {
		if (a->update_clock != b->update_clock || a->driver_id != b->driver_id || a->get_world_3d() != b->get_world_3d()) {
			return false;
		}
		auto left_clock = a->chain.settings;
		auto right_clock = b->chain.settings;
		ClothEnvironment::apply_clock(left_clock, a->use_project_clock, a->ignores_global_scale());
		ClothEnvironment::apply_clock(right_clock, b->use_project_clock, b->ignores_global_scale());
		if (left_clock.frequency != right_clock.frequency || left_clock.max_steps != right_clock.max_steps || left_clock.time_scale != right_clock.time_scale) {
			return false;
		}
		auto *left = resolve<MeshInstance3D>(a->target_id);
		auto *right = resolve<MeshInstance3D>(b->target_id);
		if (!left || !right) {
			return false;
		}
		if (left == right) {
			return true;
		}
		auto *rig = a->resolve_rig(left);
		return rig && rig == b->resolve_rig(right) && (!a->group->writer.skinned || a->group->rig_id == rig->get_instance_id()) && (!b->group->writer.skinned || b->group->rig_id == rig->get_instance_id());
	}
	// A connected component owns one clock. Registration order remains stable
	// even if scene paths or object IDs change after equipping another garment.
	static std::vector<Piece *> cohort(Piece *owner) {
		std::vector<Piece *> targets{ leader(owner) };
		if (links.is_empty()) {
			return targets;
		}
		bool changed = true;
		while (changed) {
			changed = false;
			for (ObjectID id : links) {
				auto *a = resolve<Piece>(id);
				if (!a || !a->group) {
					continue;
				}
				auto *b = partner(a);
				if (!b || a->group == b->group) {
					continue;
				}
				Piece *x = leader(a), *y = leader(b);
				if (!x || !y) {
					continue;
				}
				bool has_x = std::find(targets.begin(), targets.end(), x) != targets.end();
				bool has_y = std::find(targets.begin(), targets.end(), y) != targets.end();
				if (has_x != has_y && compatible(a, b)) {
					targets.push_back(has_x ? y : x);
					changed = true;
				}
			}
		}
		std::sort(targets.begin(), targets.end(), [](Piece *a, Piece *b) { return a->group->registration < b->group->registration; });
		return targets;
	}

	// An explicit advance() must return synchronously in Auto. Only independent
	// scene clocks can opt into the shared pre-draw barrier.
	static bool has_batch_peer(Piece *clock, const std::vector<Piece *> &targets) {
		if (Piece::owners.size() <= int(targets.size())) {
			return false;
		}
		int load = 0;
		for (auto *target : targets) {
			for (ObjectID id : target->group->members) {
				auto *p = resolve<Piece>(id);
				if (p && !p->frozen) {
					load += p->get_particle_count() + (p->self_collision || p->sync_mode ? 256 : 0);
				}
			}
		}
		if (!load) {
			return false;
		}
		for (const auto &entry : Piece::owners) {
			auto *p = entry.value->members.is_empty() ? nullptr : resolve<Piece>(entry.value->members[0]);
			if (!p || p->is_manual_clock() || !p->enabled || p->saving || !p->is_inside_tree() || !p->can_process() || p->get_world_3d() != clock->get_world_3d() ||
					(p->solve_mode != Piece::SOLVE_AUTO && p->solve_mode != Piece::SOLVE_BATCH) || std::find(targets.begin(), targets.end(), p) != targets.end()) {
				continue;
			}
			for (ObjectID id : entry.value->members) {
				auto *member = resolve<Piece>(id);
				if (!member || member->frozen || member->environment.state != ClothEnvironment::ACTIVE) {
					continue;
				}
				load += member->get_particle_count() + (member->self_collision || member->sync_mode ? 256 : 0);
				if (load >= 256) {
					return true;
				}
			}
		}
		return false;
	}
	static bool valid(const Sample &sample) {
		auto *p = resolve<Piece>(sample.owner);
		auto *target = resolve<MeshInstance3D>(sample.target);
		for (Node *node = target; node; node = node->get_parent()) {
			if (node->is_queued_for_deletion()) {
				return false;
			}
		}
		if (p && p->group && p->group->writer.skinned) {
			auto *rig = resolve<Skeleton3D>(p->group->rig_id);
			if (!rig || !rig->is_inside_tree() || !target || target->get_node_or_null(p->group->path) != rig) {
				return false;
			}
		}
		return p && p->generation == sample.generation && p->is_inside_tree() && p->enabled && !p->saving && !p->is_queued_for_deletion() &&
				p->target_id == sample.target && p->group && target && target->is_inside_tree() &&
				p->get_node_or_null(p->target_path) == target && p->group->matches(target) && p->get_world_3d()->get_instance_id() == sample.world && target->get_world_3d() == p->get_world_3d();
	}
	static bool bind(Frame &frame) {
		for (auto &s : frame.samples) {
			if (!valid(s)) {
				return false;
			}
		}
		for (size_t i = 0; i < frame.samples.size(); ++i) {
			auto &s = frame.samples[i];
			auto &piece = frame.work[i];
			auto *owner = resolve<Piece>(s.owner);
			if (owner->has_connections(SNAME("pre_simulation"))) {
				owner->call_deferred("emit_signal", "pre_simulation");
			}
			auto &chain = owner->chain;
			frame.saved.push_back(chain.settings);
			chain.settings = s.settings;
			piece.chain = &chain;
			piece.input = &s.input;
		}
		return true;
	}
	static void complete(Frame &frame, int width) {
		if (profiling) {
			metrics.contacts += frame.contact_usec;
		}
		for (size_t i = 0; i < frame.work.size(); ++i) {
			const auto &s = frame.samples[i];
			auto *p = resolve<Piece>(s.owner);
			p->chain.settings = frame.saved[i];
			if (p->has_connections(SNAME("post_simulation"))) {
				p->call_deferred("emit_signal", "post_simulation");
			}
			p->collision_stats = frame.work[i].stats;
			p->total_steps += p->chain.last_steps;
			p->solved_sequence = s.sequence;
			p->batch_width = width;
			p->last_mode = frame.mode;
		}
	}
	static Error upload(Piece *owner) {
		const uint64_t before = owner->group->submissions;
		const uint64_t start = profiling ? micros() : 0;
		Error err = owner->publish_target(resolve<MeshInstance3D>(owner->target_id), false, profiling ? &metrics.commit : nullptr);
		if (profiling) {
			metrics.upload += micros() - start;
			if (owner->group && owner->group->submissions != before) {
				metrics.bytes += owner->group->writer.upload_bytes();
				++metrics.submissions;
			}
		}
		return err;
	}

	static Error publish(Frame &frame) {
		uint64_t start = profiling ? micros() : 0;
		std::vector<Piece *> targets;
		for (size_t i = 0; i < frame.samples.size(); ++i) {
			const auto &s = frame.samples[i];
			if (!valid(s)) {
				return ERR_BUSY;
			}
			Piece *p = resolve<Piece>(s.owner);
			if (frame.work[i].held_pose.empty()) {
				p->display_view().map(p->group->writer);
			}
			auto *owner = leader(p);
			if (std::find(targets.begin(), targets.end(), owner) == targets.end()) {
				targets.push_back(owner);
			}
		}
		if (profiling) {
			metrics.map += micros() - start;
		}
		for (auto *owner : targets) {
			Error err = upload(owner);
			if (err != OK) {
				return err;
			}
		}
		return OK;
	}

	// One writer per target. All views live in a single contiguous array
	// until the display group has joined. No Node or RS access in run().
	struct Last {
		int wave = -1;
		int output = -1;
	};
	struct View {
		Piece::Display piece;
		const Sample *sample = nullptr;
		bool map = false;
	};
	struct Output {
		std::shared_ptr<ClothTarget> target;
		Vector<ObjectID> members;
		ObjectID id;
		size_t first = 0;
		size_t count = 0;
		Error result = OK;
		bool skip = false;
		uint64_t map_time = 0, pack_time = 0;

		void run(const std::vector<View> &views, bool measure) {
			auto &writer = target->writer;
			const uint64_t start = measure ? micros() : 0;
			for (size_t i = first; i < first + count; ++i) {
				if (views[i].map) {
					views[i].piece.map(writer);
				}
			}
			const uint64_t mapped = measure ? micros() : 0;
			if (!skip) {
				auto *points = writer.begin_composition();
				auto *mask = writer.simulated.ptrw();
				for (size_t i = first; i < first + count; ++i) {
					views[i].piece.compose(points, mask, writer.frame_delta);
				}
				result = writer.pack();
			}
			if (measure) {
				map_time = mapped - start;
				pack_time = micros() - mapped;
			}
		}

		bool can_commit(const std::vector<View> &views) const {
			if (skip || members != target->members) {
				return false;
			}
			for (size_t i = first; i < first + count; ++i) {
				if (views[i].sample && !valid(*views[i].sample)) {
					return false;
				}
			}
			return true;
		}
	};

	static void publish_batch(std::vector<Frame> &frames, const std::vector<int> &waves, HashMap<ObjectID, Last> &last) {
		const bool measure = profiling;
		const uint64_t start = measure ? micros() : 0;
		std::vector<Output> outputs;
		std::vector<View> views;
		outputs.reserve(last.size());
		views.reserve(last.size());
		int64_t vertices = 0;
		int64_t reduced = 0;
		for (size_t j = 0; j < frames.size(); ++j) {
			const auto &f = frames[j];
			if (waves[j] < 0 || f.saved.empty()) {
				continue;
			}
			for (size_t i = 0; i < f.samples.size(); ++i) {
				const Sample &sample = f.samples[i];
				auto &slot = last[sample.target];
				if (slot.wave != waves[j] || !valid(sample)) {
					continue;
				}
				auto *p = resolve<Piece>(sample.owner);
				if (slot.output < 0) {
					slot.output = int(outputs.size());
					Output &out = outputs.emplace_back();
					out.target = p->group;
					out.members = out.target->members;
					out.first = views.size();
					out.id = sample.target;
					for (ObjectID id : out.members) {
						auto *member = resolve<Piece>(id);
						if (!member || member->saving || !member->is_inside_tree() || !member->proxy) {
							out.skip = true;
							break;
						}
						out.skip |= member->pause_mesh_updates;
						views.push_back({ member->display_view() });
						++out.count;
					}
					if (!out.skip) {
						vertices += out.target->writer.rest.size();
					}
				}
				Output &out = outputs[slot.output];
				const int idx = out.members.find(sample.owner);
				if (idx < 0 || size_t(idx) >= out.count) {
					out.skip = true;
					continue;
				}
				View &view = views[out.first + idx];
				view.sample = &sample;
				view.map = f.work[i].held_pose.empty();
				if (view.map && view.piece.reduced) {
					reduced += p->sources.size();
				}
			}
		}

		// Different outputs never consume one another's mapped positions.
		// Finish all pieces of one target before packing that same target.
		// The 1,800-vertex collision crowds favor inline display, while
		// 3,000 full-density cape vertices benefit from parallel packing.
		constexpr int pack_threshold = 2048;
		const bool parallel = reduced >= 512 || vertices >= pack_threshold;
		const uint64_t prepared = measure ? micros() : 0;
		parallel_for(parallel ? dispatch<true> : nullptr, uint32_t(outputs.size()), [&](uint32_t i) {
			outputs[i].run(views, measure);
		});
		const uint64_t packed = measure ? micros() : 0;
		for (auto &out : outputs) {
			if (measure) {
				metrics.batch_map += out.map_time;
				metrics.batch_pack += out.pack_time;
			}
			// Earlier uploads may have triggered resource/scene callbacks.
			if (!out.can_commit(views)) {
				continue;
			}
			auto *mesh = resolve<MeshInstance3D>(out.id);
			if (out.result != OK) {
				out.target->restore(mesh);
				WARN_PRINT_ONCE("Failed to pack cloth surface.");
			} else if (out.target->commit(mesh) != OK) {
				WARN_PRINT_ONCE("Cloth mesh batch lost its render target before submission.");
			} else if (measure) {
				metrics.bytes += out.target->writer.upload_bytes();
				++metrics.submissions;
			}
		}
		if (measure) {
			const uint64_t end = micros();
			metrics.prepare += prepared - start;
			metrics.fused += packed - prepared;
			metrics.upload += end - packed;
			metrics.commit += end - packed;
		}
	}

	static void flush() {
		if (queue.empty()) {
			return;
		}
		std::vector<Frame> frames;
		frames.swap(queue);
		// Dequeue independent targets in waves. Two samples of the same instance
		// never share a wave, even across a change of synchronization partner.
		std::vector<int> waves(frames.size(), -1);
		HashMap<ObjectID, Last> last;
		int end = 0;
		for (size_t j = 0; j < frames.size(); ++j) {
			int wave = 0;
			auto &f = frames[j];
			// Drop only stale generations. Preserve every live sample and
			// remap links after compaction, including links to later members.
			std::vector<int> remap(f.samples.size(), -1);
			size_t keep = 0;
			for (size_t i = 0; i < f.samples.size(); ++i) {
				auto &s = f.samples[i];
				auto *p = resolve<Piece>(s.owner);
				if (p && p->generation == s.generation) {
					p->pending_count = MAX(0, p->pending_count - 1);
				}
				if (!valid(s)) {
					continue;
				}
				if (auto *prev = last.getptr(s.target)) {
					wave = MAX(wave, prev->wave + 1);
				}
				remap[i] = int(keep);
				if (i != keep) {
					f.samples[keep] = std::move(s);
					f.work[keep] = std::move(f.work[i]);
				}
				++keep;
			}
			if (!keep) {
				continue;
			}
			f.samples.resize(keep);
			f.work.resize(keep);
			for (auto &piece : f.work) {
				if (piece.partner >= 0) {
					piece.partner = remap[piece.partner];
				}
			}
			for (auto &s : frames[j].samples) {
				last[s.target].wave = wave;
			}
			waves[j] = wave;
			end = MAX(end, wave + 1);
		}
		for (int wave = 0; wave < end; ++wave) {
			std::vector<Frame *> jobs;
			for (size_t j = 0; j < frames.size(); ++j) {
				if (waves[j] == wave && bind(frames[j])) {
					jobs.push_back(&frames[j]);
				}
			}
			const bool measure = profiling;
			uint64_t start = measure ? micros() : 0;
			parallel_for(dispatch<>, uint32_t(jobs.size()), [&](uint32_t i) {
				auto &f = *jobs[i];
				SimulationGroup::advance(f.work, jobs.size() == 1 && f.split ? dispatch<> : nullptr, measure ? &f.contact_usec : nullptr);
			});
			if (measure) {
				metrics.solve += micros() - start;
			}
			for (auto *frame : jobs) {
				complete(*frame, int(jobs.size()));
			}
		}
		publish_batch(frames, waves, last);
	}

	static Error submit(Piece *owner, double delta, bool automatic) {
		uint64_t start = profiling ? micros() : 0;
		auto targets = cohort(owner);
		auto *clock = targets.front();
		const bool auto_mode = clock->solve_mode == Piece::SOLVE_AUTO;
		const bool workers = WorkerThreadPool::get_singleton()->get_thread_count() > 1;
		// Manual Batch explicitly owns its flush. Scene updates must not wait
		// for a pre-draw callback when Main::iteration can skip drawing.
		const bool batch = clock->solve_mode == Piece::SOLVE_BATCH;
		const bool can_draw = (batch || (auto_mode && workers && automatic)) && !clock->is_manual_clock() && RS::get_singleton()->is_render_loop_enabled() &&
				!OS::get_singleton()->is_in_low_processor_usage_mode() &&
				(DisplayServer::get_singleton()->can_any_window_draw() || DisplayServer::get_singleton()->has_additional_outputs());
		const bool defer = delta > 0 && ((batch && (clock->is_manual_clock() || can_draw)) || (auto_mode && workers && automatic && can_draw && has_batch_peer(clock, targets)));
		// Evaluate every target before changing any pose, writer or integrator.
		// A transition on the last target can drain the first target's history.
		std::vector<ClothEnvironment::Visibility> next_states;
		bool drain = queue.size() >= MAX_QUEUE;
		bool held_only = true;
		for (auto *piece : targets) {
			auto *target = resolve<MeshInstance3D>(piece->target_id);
			if (!target || !piece->group->matches(target)) {
				Piece::detach_replaced(*piece->group);
				return ERR_BUSY;
			}
			const Transform3D world = target->get_global_transform();
			if (!world.is_finite() || !world.basis.is_conformal() || Math::abs(world.basis.determinant()) <= CMP_EPSILON) {
				return ERR_INVALID_PARAMETER;
			}
			const AABB bounds = world.xform(piece->group->writer.bounds);
			for (ObjectID id : piece->group->members) {
				Piece *member = resolve<Piece>(id);
				if (!member || !member->is_inside_tree() || member->saving) {
					return ERR_BUSY;
				}
				held_only &= member->frozen;
				auto &env = member->environment;
				const auto next = env.evaluate(member, member->get_global_position(), bounds, member->camera_culling, member->distance_reference, member->cull_distance, member->fade_ratio, member->visibility_notifier);
				next_states.push_back(next);
				const auto state = member->frozen && next == ClothEnvironment::ACTIVE ? ClothEnvironment::KEEP : next;
				if (member->pending_count && (!member->anchor_path.is_empty() || !member->pending_force.is_zero_approx() || state != env.state || !defer || member->pending_count >= MAX_HISTORY || member->reset_pending || (target->get_global_position() - member->origin).length_squared() > 1024)) {
					drain = true;
				}
				if (member->sync_mode) {
					auto *peer = partner(member);
					if (peer && !compatible(member, peer)) {
						member->diagnostic = "Mutual collision requires the same skeleton, world, clock, frequency, step budget and time scale.";
						return ERR_INVALID_PARAMETER;
					}
				}
			}
		}
		if (drain) {
			if (profiling) {
				metrics.sample += micros() - start;
			}
			flush();
			if (profiling) {
				start = micros();
			}
		}

		Frame frame;
		std::vector<Piece *> active;
		Vector3 reference;
		size_t state_index = 0;
		for (auto *piece : targets) {
			auto *target = resolve<MeshInstance3D>(piece->target_id);
			auto shared = piece->group;
			auto &writer = shared->writer;
			const Transform3D world = target->get_global_transform();
			std::vector<ClothEnvironment::Visibility> states;
			bool restore = false;
			bool visible = false;

			bool skip_upload = false;
			const size_t base = state_index;
			for (ObjectID id : shared->members) {
				Piece *member = resolve<Piece>(id);
				auto &env = member->environment;
				states.push_back(env.state);
				const auto next = next_states[state_index++];
				visible |= next == ClothEnvironment::ACTIVE;

				skip_upload |= member->pause_mesh_updates;
				env.state = member->frozen && next == ClothEnvironment::ACTIVE ? ClothEnvironment::KEEP : next;
				restore |= env.state != ClothEnvironment::ACTIVE && env.state != ClothEnvironment::KEEP;
				member->chain.last_steps = 0;
			}
			if (restore) {
				shared->restore(target);
				writer.positions = writer.rest;
				writer.bounds = shared->source->get_aabb();
				for (ObjectID id : shared->members) {
					auto *member = resolve<Piece>(id);
					if (!member->reset_pending) {
						std::fill(member->displacement.begin(), member->displacement.end(), Vector3());
						std::fill(member->frame_rotations.begin(), member->frame_rotations.end(), Quaternion());
					}
					member->reset_pending = true;
					member->chain.effective_weight = 0;
				}
				continue;
			}
			if (!visible) {
				continue;
			}
			// An entirely frozen cohort follows the rig, but needs neither a
			// collision proxy nor a queued solve. Only upload a changed pose.
			if (held_only && skip_upload) {
				continue;
			}
			bool unchanged = false;
			Error err = shared->sample(target, held_only ? &unchanged : nullptr);
			if (err != OK) {
				shared->restore(target);
				return err;
			}
			if (held_only) {
				for (ObjectID id : shared->members) {
					auto *member = resolve<Piece>(id);
					if (member->frames_dirty) {
						unchanged = false;
						member->frames_dirty = false;
					}
					if (member->reset_pending) {
						member->sample_pose(target, world, ClothEnvironment::ACTIVE);
						unchanged = false;
					}
				}
				if (!unchanged) {
					if (profiling) {
						metrics.sample += micros() - start;
					}
					err = upload(piece);
					if (err != OK) {
						return err;
					}
					if (profiling) {
						start = micros();
					}
				}
				continue;
			}
			size_t index = 0;
			for (ObjectID id : shared->members) {
				const auto prior = states[index];
				const auto next = next_states[base + index++];
				auto *p = resolve<Piece>(id);
				if (next != ClothEnvironment::ACTIVE) {
					continue;
				}
				bool resume = !p->reset_pending && prior == ClothEnvironment::KEEP;
				if (!p->frozen || p->reset_pending) {
					p->sample_pose(target, world, prior);
				}
				if (active.empty()) {
					reference = p->origin;
				}
				active.push_back(p);
				auto &work = frame.work.emplace_back();
				work.delta = resume ? 0 : delta;
				work.offset = pack(p->origin - reference);
				if (p->frozen) {
					// Frozen deformation follows the current animated surface. Sample
					// its proxy in this frame's space without advancing the chain.
					work.offset = pack(world.origin - reference);
					work.held_pose.resize(p->proxy->order.size());
					for (size_t k = 0; k < p->sources.size(); ++k) {
						const auto &m = p->proxy->mapping[k];
						if (m.center_weight <= 0) {
							continue;
						}
						int src = p->sources[k];
						float weight = p->weights.is_empty() ? 1.f : p->weights[src];
						Vec point = pack(world.basis.xform(writer.animated[src] + p->displacement[k] * weight));
						auto &pos = work.held_pose[m.representative];
						pos = pos + point * m.center_weight;
					}
				}
				work.measure_residual = p->measure_residual;
				work.self_collision = p->self_collision;
				work.cloth_mass = p->cloth_mass;
				work.thickness = p->surface_thickness * (world.basis.get_column(1).length() / p->bind_scale);
				work.capacity = p->candidate_capacity;
				auto &s = frame.samples.emplace_back();
				s.owner = id;
				s.generation = p->generation;
				s.target = p->target_id;
				s.world = p->get_world_3d()->get_instance_id();
				s.sequence = ++p->input_sequence;
				s.settings = p->chain.settings;
				ClothEnvironment::apply_clock(s.settings, p->use_project_clock, p->ignores_global_scale());
				if (defer) {
					s.input = p->input;
				}
			}
		}
		if (active.empty()) {
			if (profiling) {
				metrics.sample += micros() - start;
			}
			return OK;
		}
		int particles = 0;
		bool contacts = false;
		for (size_t i = 0; i < active.size(); ++i) {
			auto *p = active[i];
			particles += p->get_particle_count();
			frame.work[i].split_prediction = !auto_mode || p->get_particle_count() >= ClothEnvironment::split_threshold(clock->auto_split_threshold, clock->use_project_clock);
			frame.work[i].split_contacts = !auto_mode || p->get_particle_count() >= CONTACT_SPLIT_THRESHOLD;
			contacts |= p->self_collision;
			auto *other = partner(p);
			auto it = std::find(active.begin(), active.end(), other);
			if (other && it != active.end()) {
				contacts = true;
				frame.work[i].partner = int(it - active.begin());
				frame.work[i].two_way = p->sync_mode == 2;
			}
		}
		// Split only if the work can amortize a worker barrier. Independent
		// clocks in one wave are already parallel, so never nest dispatches.
		const bool large = particles >= ClothEnvironment::split_threshold(clock->auto_split_threshold, clock->use_project_clock);

		const bool multi = active.size() > 1 && particles >= 256;
		const bool heavy_contacts = contacts && particles >= CONTACT_SPLIT_THRESHOLD;
		frame.split = workers && (auto_mode ? (large || multi || heavy_contacts) : clock->solve_mode != Piece::SOLVE_SERIAL);
		frame.mode = defer ? Piece::SOLVE_BATCH : (frame.split ? Piece::SOLVE_PARALLEL : Piece::SOLVE_SERIAL);
		if (profiling) {
			metrics.sample += micros() - start;
		}
		if (defer) {
			for (auto *p : active) {
				++p->pending_count;
			}
			queue.push_back(std::move(frame));
			Callable draw = callable_mp_static(&ClothMesh3D::flush_pending_mesh_cloths);
			if (!RS::get_singleton()->is_connected(SNAME("frame_pre_draw"), draw)) {
				RS::get_singleton()->connect(SNAME("frame_pre_draw"), draw, Object::CONNECT_ONE_SHOT);
			}
			return OK;
		}
		for (size_t i = 0; i < active.size(); ++i) {
			auto &work = frame.work[i];
			if (active[i]->has_connections(SNAME("pre_simulation"))) {
				active[i]->call_deferred("emit_signal", "pre_simulation");
			}
			work.chain = &active[i]->chain;
			work.input = &active[i]->input;
			frame.saved.push_back(work.chain->settings);
			work.chain->settings = frame.samples[i].settings;
		}
		if (profiling) {
			start = micros();
		}
		SimulationGroup::advance(frame.work, frame.split ? dispatch<> : nullptr, profiling ? &frame.contact_usec : nullptr);
		if (profiling) {
			metrics.solve += micros() - start;
		}
		complete(frame, 1);
		return publish(frame);
	}
};

void ClothMesh3D::flush_pending_mesh_cloths() {
	ClothScheduler::flush();
}
void ClothMesh3D::shutdown_scheduler() {
	ClothScheduler::queue.clear();
	ClothScheduler::links.clear();
	ClothSource::check_released();
	auto *rs = RS::get_singleton();
	Callable draw = callable_mp_static(&ClothMesh3D::flush_pending_mesh_cloths);
	if (rs && rs->is_connected(SNAME("frame_pre_draw"), draw)) {
		rs->disconnect(SNAME("frame_pre_draw"), draw);
	}
}
void ClothMesh3D::bind_sync(bool remove) {
	if (!remove && is_inside_tree() && sync_mode > 0 && !collision_partner.is_empty()) {
		ClothScheduler::links.insert(get_instance_id());
	} else {
		ClothScheduler::links.erase(get_instance_id());
	}
}
void ClothMesh3D::set_solve_mode(int value) {
	if (pending_count) {
		flush_pending_mesh_cloths();
	}
	solve_mode = CLAMP(value, int(SOLVE_SERIAL), int(SOLVE_AUTO));
}
void ClothMesh3D::set_sync_mode(int value) {
	if (pending_count) {
		flush_pending_mesh_cloths();
	}
	sync_mode = CLAMP(value, 0, 2);
	bind_sync();
}
void ClothMesh3D::set_collision_partner(const NodePath &path) {
	if (pending_count) {
		flush_pending_mesh_cloths();
	}
	collision_partner = path;
	bind_sync();
}
void ClothMesh3D::set_frozen(bool value) {
	if (pending_count) {
		flush_pending_mesh_cloths();
	}
	frozen = value;
	if (value) {
		pending_force = Vector3();
	}
}
bool ClothMesh3D::is_group_leader() const {
	if (!group || group->members.is_empty() || group->members[0] != get_instance_id()) {
		return false;
	}
	return ClothScheduler::links.is_empty() || ClothScheduler::cohort(const_cast<ClothMesh3D *>(this)).front() == this;
}
Error ClothMesh3D::submit_group(MeshInstance3D *p_target, double p_delta, bool p_step, bool p_automatic) {
	if (!p_step) {
		return publish_target(p_target, true);
	}
	return ClothScheduler::submit(this, p_delta, p_automatic);
}
void ClothMesh3D::set_profiling_enabled(bool p_enabled) {
	profiling = p_enabled;
	metrics = {};
	task_time.store(0);
	display_time.store(0);
}
Dictionary ClothMesh3D::take_performance_stats() {
	Dictionary stats;
	stats["sample_us"] = metrics.sample;
	stats["solve_us"] = metrics.solve;
	stats["wait_us"] = metrics.wait;
	stats["task_us"] = task_time.exchange(0);
	stats["contacts_us"] = metrics.contacts;
	stats["display_us"] = metrics.prepare + metrics.fused + metrics.map + metrics.upload;
	stats["display_prepare_us"] = metrics.prepare;
	stats["display_fused_us"] = metrics.fused;
	stats["batch_map_task_us"] = metrics.batch_map;
	stats["batch_pack_task_us"] = metrics.batch_pack;
	stats["map_us"] = metrics.map;
	stats["pack_upload_us"] = metrics.upload;
	stats["upload_bytes"] = metrics.bytes;
	stats["uploads"] = metrics.submissions;
	stats["dispatches"] = metrics.dispatches;
	stats["display_dispatches"] = metrics.display_dispatches;
	stats["display_wait_us"] = metrics.display_wait;
	stats["display_task_us"] = display_time.exchange(0);
	stats["commit_us"] = metrics.commit;
	stats["pack_us"] = metrics.upload - metrics.commit;
	metrics = {};
	return stats;
}
Dictionary ClothMesh3D::get_simulation_stats() const {
	Dictionary result;
	result["broadphase_builds"] = collision_stats.broadphase_builds;
	result["narrow_visits"] = collision_stats.narrow_visits;
	result["residual_measured"] = collision_stats.residual_measured;
	result["candidates"] = collision_stats.candidates;
	result["point_face"] = collision_stats.point_face;
	result["edge_edge"] = collision_stats.edge_edge;
	result["intersections"] = collision_stats.intersections;
	result["overflow_passes"] = collision_stats.overflow_passes;
	result["oversized"] = collision_stats.oversized;
	result["grid_cell_m"] = collision_stats.grid_cell_size;
	result["source_grid_cell_m"] = collision_stats.source_grid_cell_size;
	result["parallel_ranges"] = collision_stats.parallel_ranges;
	result["prediction_ranges"] = collision_stats.prediction_ranges;
	result["peak_m"] = collision_stats.peak;
	result["residual_m"] = collision_stats.residual;
	result["shared_source_hit"] = group && group->shared_source_hit;
	result["shared_proxy_hit"] = shared_proxy_hit;
	result["queued"] = pending_count;
	result["accepted"] = input_sequence;
	result["solved"] = solved_sequence;
	result["steps"] = total_steps;
	result["batch_width"] = batch_width;
	result["resolved_mode"] = last_mode;
	return result;
}
PackedVector3Array ClothMesh3D::get_particle_velocities() const {
	PackedVector3Array values;
	values.resize(chain.get_particles().size());
	Vector3 *dst = values.ptrw();
	for (const auto &particle : chain.get_particles()) {
		*dst++ = unpack(particle.velocity);
	}
	return values;
}
