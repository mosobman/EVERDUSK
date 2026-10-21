package cbt

import "core:fmt"
//import "core:sync"
import "core:slice"
import "core:math/bits"


/*
SumReductionLevels
Level N: RangePerValue x NumOfValues
Level 0: [0, 131072] x 1, Min 18 bits (rounded up to 32 bits for alignment and atomic operations)
Level 1: [0, 65536] x 2, Min 17 bits (rounded up to 32 bits for alignment and atomic operations)
Level 2: [0, 32768] x 4, Min 16 bits (bumped to 32 bits for atomic operations)
Level 3: [0, 16384] x 8, Min 15 bits (rounded up to 32 bits for alignment and atomic operations)
Level 4: [0, 8192] x 16, Min 14 bits (rounded up to 32 bits for alignment and atomic operations)
Level 5: [0, 4096] x 32, Min 13 bits (rounded up to 32 bits for alignment and atomic operations)
Level 6: [0, 2048] x 64, Min 12 bits (rounded up to 32 bits for alignment and atomic operations)

Level 7: [0, 1024] x 128, Min 11 bits (rounded up to 16 bits for alignment)
Level 8: [0, 512] x 256, Min 10 bits (rounded up to 16 bits for alignment)
Level 9: [0, 256] x 512, Min 9 bits (rounded up to 16 bits for alignment)
Level 10: [0, 128] x 1024, Min 8 bits

Level 11: [0, 64] x 2048, Min 7 bits (Virtual)
Level 12: [0, 32] x 4096, Min 6 bits (Virtual)
Level 13: [0, 16] x 16384, Min 5 bits (Virtual)
Level 14: [0, 8] x 32768, Min 4 bits (Virtual)
Level 15: [0, 4] x 65536, Min 3 bits (Virtual)
Level 16: [0, 2] x 131072, Min 2 bits (Virtual)

Level 17: Raw 64 bits representation

MemoryOperations
uint32_t available_memory(...)
uint32_t allocated_memory(...)
uint32_t atomic_allocation(...)
uint32_t atomic_deallocation(...)

bool try_reserve(uint32_t* slot, uint32_t cap)
{
	uint32_t old = atomicLoad(slot);

	while (old < cap)
	{
		if (atomicCAS(slot, old, old + 1) == old)
			return true;

		old = atomicLoad(slot);
	}

	return false;
}

(16)
 ├── (8)
 │    ├── (4)
 │    │    ├── (2)
 │    │    └── (2)
 │    └── (4)
 │         ├── (2)
 │         └── (2)
 └── (8)
	  ├── (4)
	  │    ├── (2)
	  │    └── (2)
	  └── (4)
		   ├── (2)
		   └── (2)
*/

LEVELS :: 12


Level :: struct {
	cap: u32,
	slots: []u32,
}
SumReductionTree :: struct($T: typeid) {
	levels: []Level,
	bitfields: []u64,
	data: []T,
}
make_sumreduction_tree :: proc($T: typeid, #any_int levels: uint=LEVELS) -> (tree: SumReductionTree(T)) {
	tree.levels = make([]Level, levels)
	for &level,i in tree.levels {
		N := cast(uint)(int(levels) - i + 5)
		level.cap = 1<<N
		level.slots = make([]u32, 1<<uint(i))
	}
	tree.bitfields = make([]u64, 1<<(levels-1))
	tree.data = make([]T, len(tree.bitfields)<<6)
	return
}
mimic_sumreduction_tree :: proc(src: ^SumReductionTree($T), dst: ^SumReductionTree($U)) {
	for &level,i in dst.levels {
		copy(level.slots, src.levels[i].slots)
	}
	copy(dst.bitfields, src.bitfields)
	for I in 0..<dst.levels[0].slots[0] {
		i := to_index(bin_to_slot(dst, I))
		dst.data[i] = {}
	}
	return
}
reset_sumreduction_tree :: proc(tree: ^SumReductionTree($T)) {
	//for I in 0..<tree.levels[0].slots[0] {
	//	i := to_index(bin_to_slot(tree, I))
	//	tree.data[i] = {}
	//}
	for &level,_ in tree.levels {
		slice.zero(level.slots)
	}
	slice.zero(tree.bitfields)
}
destroy_sumreduction_tree :: proc(tree: ^SumReductionTree($T)) {
	for _,i in tree.levels {
		delete(tree.levels[i].slots)
	}
	delete(tree.levels)
	delete(tree.bitfields)
	delete(tree.data)
}
to_index :: proc(slot: int, bitindex: u8) -> (index: int) {
	return (slot << 6) | int(bitindex)
}
from_index :: proc(index: int) -> (slot: int, bitindex: u8) {
	slot = (index >> 6)
	bitindex = u8(index & 0x3F)
	return
}
bin_to_slot :: bin_to_slot_CHEAP
bin_to_slot_DEFAULT :: proc(tree: ^SumReductionTree($T), bin: u32) -> (slot: int, bitindex: u8) #no_bounds_check {
	slot = 0; sum := u32(0)
	for level,_ in tree.levels {
		if sum+level.slots[slot] > bin {
			slot += 0
		} else if sum+level.slots[slot]+level.slots[slot+1] > bin {
			sum += level.slots[slot]
			slot += 1
		}
		slot <<= 1
	}
	slot >>= 1
	bitindex = nth_set_bit(tree.bitfields[slot], u8(bin-sum))
	return
}
bin_to_slot_CHEAP :: proc(tree: ^SumReductionTree($T), bin: u32) -> (slot: int, bitindex: u8) #no_bounds_check {
	slot = 0
	rank := bin

	for level, _ in tree.levels {
		left_count := level.slots[slot]

		if rank < left_count {
			slot <<= 1
		} else {
			rank -= left_count
			slot = (slot << 1) | 1
		}
	}

	bitindex = nth_set_bit(tree.bitfields[slot], u8(rank))
	return
}
slot_to_bin :: proc(tree: ^SumReductionTree($T), slot: int, bitindex: u8) -> (bin: u32) {
	for i in 0..<slot {
		bin += tree.levels[len(tree.levels)-1].slots[i]
	}
	bin += u32(bit_set_nth(tree.bitfields[slot], bitindex))
	return
}
allocate :: proc(tree: ^SumReductionTree($T)) -> (slot: int, bitindex: u8) {
	slot = 0
	for &level in tree.levels {
		if try_increment(&level.slots[slot+0], level.cap) { slot = (slot+0) }
		else if try_increment(&level.slots[slot+1], level.cap) { slot = (slot+1) }
		else do unreachable()
		slot <<= 1
	}
	slot >>= 1
	bitindex = try_reserve(&tree.bitfields[slot])
	//fmt.printfln("Allocated(%p): slot {} @ {}", tree, slot, bitindex)
	return
}
deallocate :: proc(tree: ^SumReductionTree($T), slot: int, bitindex: u8) {
	slot := slot
	//sync.atomic_xor(&tree.bitfields[slot], 1<<bitindex)
	tree.bitfields[slot] &= ~u64(1<<bitindex)
	for j in 1..=len(tree.levels) {
		i := len(tree.levels)-j
		level := &tree.levels[i]
		//sync.atomic_sub(&level.slots[slot], 1)
		level.slots[slot] -= 1
		slot >>= 1
	}
	//fmt.printfln("Deallocated(%p): slot {} @ {}", tree, slot, bitindex)
}


// at least 1 zero must exist in `value`
find_zero :: proc(value: u64) -> u8 {
	return cast(u8)(bits.count_trailing_zeros(~value))
}
nth_set_bit :: nth_set_bit_SWAR
nth_set_bit_DEFAULT :: proc(value: u64, index: u8) -> (bitindex: u8) {
	n := index; mask := value
	for n>0 {
		mask &= (mask-1)
		n -= 1
	}
	return cast(u8)bits.count_trailing_zeros(mask)
}
NTH_LOW4     :: u64(0x1111_1111_1111_1111)
NTH_LOW8     :: u64(0x0101_0101_0101_0101)
NTH_HIGH8    :: u64(0x8080_8080_8080_8080)
NTH_DIAGONAL :: u64(0x8040_2010_0804_0201)

nth_set_bit_SWAR :: proc(value: u64, index: u8) -> (bitindex: u8) {
	rank := cast(u64)index

	// 1. Parallel population count of each byte.
	lane_ones := value - ((value & (0xA * NTH_LOW4)) >> 1)
	lane_ones = (lane_ones & (0x3 * NTH_LOW4)) +
		((lane_ones >> 2) & (0x3 * NTH_LOW4))
	lane_ones = (lane_ones + (lane_ones >> 4)) & (0xF * NTH_LOW8)

	// 2. Inclusive prefix sum of byte population counts.
	prefix_ones := lane_ones * NTH_LOW8

	// The highest byte contains the total population count.
	if rank >= (prefix_ones >> 56) {
		return 64
	}

	// 3. Find the byte containing the requested bit.
	lanes_before := ((rank * NTH_LOW8 | NTH_HIGH8) - prefix_ones) & NTH_HIGH8
	lane_index := ((lanes_before >> 7) * NTH_LOW8) >> 56
	lane_shift := lane_index * 8

	// Rank within the selected byte.
	rank_in_lane := rank - (((prefix_ones << 8) >> lane_shift) & 0xFF)

	// 4. Broadcast the selected byte and isolate its diagonal bits.
	bits_per_lane := ((value >> lane_shift) & 0xFF) * NTH_LOW8 & NTH_DIAGONAL

	// Mark nonzero lanes and compute their prefix sums.
	lanes_nonzero := (((bits_per_lane | NTH_HIGH8) - NTH_LOW8) |
		bits_per_lane) & NTH_HIGH8
	prefix_bits := (lanes_nonzero >> 7) * NTH_LOW8

	// 5. Locate the requested bit within the byte.
	lanes_before_bit := ((rank_in_lane * NTH_LOW8 | NTH_HIGH8) -
		prefix_bits) & NTH_HIGH8
	bit_index := ((lanes_before_bit >> 7) * NTH_LOW8) >> 56

	return cast(u8)(lane_shift + bit_index)
}
bit_set_nth :: proc(value: u64, bitindex: u8) -> (index: u8) {
	mask := value & ((u64(1) << bitindex) - 1)
	return cast(u8)bits.count_ones(mask)
}
// Sets first zero in `value` to 1
set_first_zero_to_one :: proc(value: u64) -> (newvalue: u64, bitindex: u8) {
	bitindex = find_zero(value)
	newvalue = value | (1<<bitindex)
	return
}
// will reserve a bit (assume safe context)
try_reserve :: proc(bitfield: ^u64) -> (bitindex: u8) {
	//old := sync.atomic_load(bitfield)
	//
	//updated: bool
	//newvalue: u64
	//for (!updated) {
	//	newvalue, bitindex = set_first_zero_to_one(old)
	//	old, updated = sync.atomic_compare_exchange_strong(bitfield, old, newvalue)
	//}
	newvalue: u64
	newvalue, bitindex = set_first_zero_to_one(bitfield^)
	bitfield^ = newvalue

	return
}
// will try to increment a number
try_increment :: proc(slot: ^u32, cap: u32) -> (updated: bool) {
	//old := sync.atomic_load(slot)
	//for (old < cap) {
	//	old, updated = sync.atomic_compare_exchange_strong(slot, old, old+1)
	//	if updated do return true
	//}
	if slot^ < cap {
		slot^ += 1
		return true
	}

	return false
}


display_tree :: proc(tree: ^SumReductionTree($T)) {
	//for level in tree.levels do fmt.printfln("%v", level)
	fmt.printfln("SumReductionTree({},{}):", len(tree.levels), typeid_of(T))
	i := 0
	for bitfield in tree.bitfields {
		fmt.printfln("%064b", bitfield)
		i += 1
		if (i > 40) {
			fmt.println("...")
			break
		}
	}
	fmt.printfln("  {} levels", len(tree.levels))
	fmt.printfln("  {}x64 bitfield", len(tree.bitfields))
	memory_data := size_of(type_of(tree.data[0])) * len(tree.data)
	memory_other := size_of(tree) +
		size_of(type_of(tree.bitfields[0])) * len(tree.bitfields) +
		size_of(type_of(tree.levels[0])) * len(tree.levels)
	fmt.printfln("memory footprint approx.:")
	fmt.printfln("  tree: ~%M", memory_other)
	fmt.printfln("  data: ~%M", memory_data)
	fmt.printfln("    total: ~%M", memory_other+memory_data)
}
tree_footprint :: proc(tree: ^SumReductionTree($T)) -> int {
	return size_of(type_of(tree.data[0])) * len(tree.data) + size_of(tree) +
		size_of(type_of(tree.bitfields[0])) * len(tree.bitfields) +
		size_of(type_of(tree.levels[0])) * len(tree.levels)
}
tree_insert :: proc(tree: ^SumReductionTree($T), value: T) -> (index: int) {
	index = to_index(allocate(tree))
	tree.data[index] = value
	return
}
tree_remove :: proc(tree: ^SumReductionTree($T), index: int) -> (value: T) {
	value = tree.data[index]
	deallocate(tree, from_index(index))
	tree.data[index] = T{}
	return
}



sumreduction_test :: proc() {
	test := make_sumreduction_tree(u8,2)
	for i in 0..<120 {
		test.data[to_index(allocate(&test))] = u8(i)
	}
	deallocate(&test, bin_to_slot(&test, 2))
	deallocate(&test, bin_to_slot(&test, 2))
	deallocate(&test, bin_to_slot(&test, 2))
	deallocate(&test, bin_to_slot(&test, 68))
	deallocate(&test, bin_to_slot(&test, 68))
	deallocate(&test, bin_to_slot(&test, 68))
	display_tree(&test)

	for I in 0..<test.levels[0].slots[0] {
		slot,bint := bin_to_slot(&test, I)
		index := slot_to_bin(&test, slot,bint)
		Dindex := to_index(slot,bint)
		fmt.printfln("({}) {}:{} => {}/{}", I, slot, bint, Dindex, index)
	}
}
