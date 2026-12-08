#include <cstdint>
#include <cstddef>
#include <new>

#if defined(_WIN32)
#define H8_EXPORT extern "C" __declspec(dllexport)
#else
#define H8_EXPORT extern "C" __attribute__((visibility("default")))
#endif

namespace {
constexpr uint32_t H = 0x20, N = 8, Z = 4, V = 2, C = 1;

// The first 14 words are the Dart FFI transfer buffer. Dart's allocated
// banks view the same memory; bank flags preserve sparse/device semantics.
struct Cpu {
  uint32_t er[8], pc, ccr, cycles, last_states, allocation_barrier, last_pc;
  uint8_t memory[1 << 24];
  uint8_t banks[256];
  uint32_t dirty[8193];
  uint8_t dirty_flags[65536];
  uint32_t fetch_extra, data_extra, wait_states;

  static bool on_chip_ram(uint32_t address) {
    return address >= 0xFFFD10 && address <= 0xFFFF0F;
  }

  uint32_t byte(uint32_t address) const {
    address &= 0xFFFFFF;
    return banks[address >> 16] & 1 ? memory[address] : 0;
  }

  bool access(uint32_t address, int bits, bool store) {
    address &= bits == 8 ? 0xFFFFFF : 0xFFFFFE;
    for (int i = 0; i < bits / 8; ++i) {
      const uint32_t a = (address + i) & 0xFFFFFF;
      const uint8_t flags = banks[a >> 16];
      if (a >= 0xFFFF10 || !(flags & (store ? 4 : 2))) return false;
      if (store && !(flags & 1)) {
        allocation_barrier = 1;
        return false;
      }
    }
    return true;
  }

  uint32_t load(uint32_t address, int bits) {
    const uint32_t original = address;
    address &= bits == 8 ? 0xFFFFFF : 0xFFFFFE;
    uint32_t value = 0;
    for (int i = 0; i < bits / 8; ++i) {
      value = (value << 8) | byte(address + i);
      if (!on_chip_ram(bits == 8 ? original : (address + i) & 0xFFFFFF)) {
        wait_states += data_extra;
      }
    }
    return value;
  }

  void store(uint32_t address, uint32_t value, int bits) {
    const uint32_t original = address;
    address &= bits == 8 ? 0xFFFFFF : 0xFFFFFE;
    for (int i = 0; i < bits / 8; ++i) {
      const uint32_t a = (address + i) & 0xFFFFFF, page = a >> 8;
      if (!on_chip_ram(bits == 8 ? original : a)) wait_states += data_extra;
      memory[a] = uint8_t(value >> (bits - 8 - i * 8));
      if (!dirty_flags[page]) {
        dirty_flags[page] = 1;
        dirty[1 + dirty[0]++] = page;
      }
    }
  }

  bool move(uint32_t address, int reg, int bits, bool to_memory,
            int update_reg = -1, uint32_t update = 0) {
    if (!access(address, bits, to_memory)) return false;
    if (update_reg >= 0) er[update_reg] = update;
    const uint32_t value = to_memory ? read(reg, bits) : load(address, bits);
    if (to_memory) store(address, value, bits);
    else write(reg, value, bits);
    nz(value, bits);
    return true;
  }

  uint32_t read(int r, int bits) const {
    if (bits == 32) return er[r & 7];
    if (bits == 16) return (er[r & 7] >> (r < 8 ? 0 : 16)) & 0xFFFF;
    return (er[r & 7] >> (r < 8 ? 8 : 0)) & 0xFF;
  }

  void write(int r, uint32_t value, int bits) {
    if (bits == 32) {
      er[r & 7] = value;
      return;
    }
    const int shift = bits == 16 ? (r < 8 ? 0 : 16) : (r < 8 ? 8 : 0);
    const uint32_t mask = (bits == 16 ? 0xFFFFu : 0xFFu) << shift;
    er[r & 7] = (er[r & 7] & ~mask) | ((value << shift) & mask);
  }

  static uint32_t mask(int bits) {
    return bits == 32 ? UINT32_MAX : (1u << bits) - 1;
  }

  void nz(uint32_t value, int bits) {
    ccr = (ccr & ~(N | Z | V)) |
          ((value & (1u << (bits - 1))) ? N : 0) | (value == 0 ? Z : 0);
  }

  uint32_t arith(uint32_t a, uint32_t b, int bits, bool sub, bool extend = false) {
    const uint32_t old_z = ccr & Z;
    const uint32_t carry = extend && (ccr & C) ? 1 : 0;
    const int64_t result = sub ? int64_t(a) - b - carry : int64_t(a) + b + carry;
    const uint32_t r = uint32_t(result), value = r & mask(bits);
    const uint32_t sign = 1u << (bits - 1);
    const uint32_t half = bits == 8 ? 0x10 : bits == 16 ? 0x1000 : 0x10000000;
    ccr &= ~(H | N | Z | V | C);
    if ((a ^ b ^ r) & half) ccr |= H;
    if (value & sign) ccr |= N;
    if (value == 0) ccr |= extend ? old_z : Z;
    if ((sub ? (a ^ b) : ~(a ^ b)) & (a ^ r) & sign) ccr |= V;
    if (sub ? result < 0 : uint64_t(result) > mask(bits)) ccr |= C;
    return value;
  }

  uint32_t inc(uint32_t a, int delta, int bits) {
    const uint32_t r = (a + uint32_t(delta)) & mask(bits);
    nz(r, bits);
    if ((delta > 0 ? (~a & r) : (a & ~r)) & (1u << (bits - 1))) ccr |= V;
    return r;
  }

  bool cond(int cc) const {
    const bool c = ccr & C, z = ccr & Z, n = ccr & N, v = ccr & V;
    switch (cc) {
      case 0: return true;
      case 1: return false;
      case 2: return !(c || z);
      case 3: return c || z;
      case 4: return !c;
      case 5: return c;
      case 6: return !z;
      case 7: return z;
      case 8: return !v;
      case 9: return v;
      case 10: return !n;
      case 11: return n;
      case 12: return n == v;
      case 13: return n != v;
      case 14: return !z && n == v;
      default: return z || n != v;
    }
  }

  uint32_t word(uint32_t at) {
    at &= 0xFFFFFE;
    if (!on_chip_ram(at)) wait_states += fetch_extra;
    return (byte(at) << 8) | byte(at + 1);
  }

  // Unsupported instructions must leave every field unchanged. The caller
  // then executes that exact instruction through the reference interpreter.
  bool step() {
    wait_states = 0;
    const uint32_t w = word(pc), op = w >> 8, b = w & 255;
    const int src = b >> 4, dst = b & 15;
    uint32_t next = (pc + 2) & 0xFFFFFF, states = 2;
    if (op >= 0x80) {
      const int rd = op & 15;
      const uint32_t a = read(rd, 8);
      uint32_t r;
      switch (op >> 4) {
        case 8: r = arith(a, b, 8, false); break;
        case 9: r = arith(a, b, 8, false, true); break;
        case 10: arith(a, b, 8, true); r = a; break;
        case 11: r = arith(a, b, 8, true, true); break;
        case 12: r = a | b; nz(r, 8); break;
        case 13: r = a ^ b; nz(r, 8); break;
        case 14: r = a & b; nz(r, 8); break;
        default: r = b; nz(r, 8); break;
      }
      write(rd, r, 8);
    } else if (op >= 0x40 && op <= 0x4F) {
      if (cond(op & 15)) next = (next + (b < 128 ? b : b - 256)) & 0xFFFFFF;
      states = 4;
    } else {
      switch (op) {
        case 0x00:
          if (b != 0) return false;
          break;
        case 0x02:
          if (src != 0) return false;
          write(dst, ccr, 8);
          break;
        case 0x01: {
          if (b != 0) return false;
          const uint32_t w1 = word(pc + 2), op1 = w1 >> 8, b1 = w1 & 255;
          const int rn = (b1 >> 4) & 7, rd = b1 & 7;
          const bool to_memory = b1 & 128;
          if (b1 & 8) return false;
          uint32_t address = er[rn];
          int update_reg = -1;
          uint32_t update = 0;
          next = (pc + 4) & 0xFFFFFF;
          states = 8;
          switch (op1) {
            case 0x69: break;
            case 0x6B: {
              const int mode = (b1 >> 4) & 7;
              if (mode == 0) {
                const uint32_t d = word(pc + 4);
                address = d < 32768 ? d : d | 0xFF0000;
                next = (pc + 6) & 0xFFFFFF;
                states = 10;
              } else if (mode == 2) {
                address = ((word(pc + 4) & 255) << 16) | word(pc + 6);
                next = (pc + 8) & 0xFFFFFF;
                states = 12;
              } else return false;
              break;
            }
            case 0x6D:
              update_reg = rn;
              update = address + (to_memory ? uint32_t(-4) : 4);
              if (to_memory) address = update;
              states = 10;
              break;
            case 0x6F: {
              const uint32_t d = word(pc + 4);
              address += d < 32768 ? d : d - 65536;
              next = (pc + 6) & 0xFFFFFF;
              states = 10;
              break;
            }
            default: return false;
          }
          if (!move(address, rd, 32, to_memory, update_reg, update)) return false;
          break;
        }
        // Changes to CCR, exceptions, and every data-bus operation are
        // barriers. In particular no block can change the interrupt mask.
        case 0x08: case 0x09: case 0x18: case 0x19:
        case 0x1C: case 0x1D: case 0x0E: case 0x1E: {
          const int bits = (op == 9 || op == 0x19 || op == 0x1D) ? 16 : 8;
          const bool sub = op >= 0x18;
          const bool extend = op == 0x0E || op == 0x1E;
          const uint32_t r = arith(read(dst, bits), read(src, bits), bits, sub, extend);
          if (op != 0x1C && op != 0x1D) write(dst, r, bits);
          break;
        }
        case 0x0A: case 0x1A:
          if (b & 0x80) {
            if (dst >= 8) return false;
            write(dst, arith(read(dst, 32), read(src & 7, 32), 32, op == 0x1A), 32);
          } else if (src == 0) {
            write(dst, inc(read(dst, 8), op == 0x0A ? 1 : -1, 8), 8);
          } else {
            return false;
          }
          break;
        case 0x0B: case 0x1B: {
          const int sign = op == 0x0B ? 1 : -1;
          if (src == 0 || src == 8 || src == 9) {
            if (dst >= 8) return false;
            const int amount = src == 0 ? 1 : src == 8 ? 2 : 4;
            write(dst, read(dst, 32) + uint32_t(sign * amount), 32);
          } else if (src == 5 || src == 13 || src == 7 || src == 15) {
            const int bits = (src & 7) == 5 ? 16 : 32;
            if (bits == 32 && dst >= 8) return false;
            write(dst, inc(read(dst, bits), sign * (src >= 8 ? 2 : 1), bits), bits);
          } else {
            return false;
          }
          break;
        }
        case 0x0C: case 0x0D: {
          const int bits = op == 0x0C ? 8 : 16;
          const uint32_t value = read(src, bits);
          write(dst, value, bits);
          nz(value, bits);
          break;
        }
        case 0x0F: case 0x1F:
          if (!(b & 0x80) || dst >= 8) return false;
          if (op == 0x0F) {
            const uint32_t value = read(src & 7, 32);
            write(dst, value, 32);
            nz(value, 32);
          } else {
            arith(read(dst, 32), read(src & 7, 32), 32, true);
          }
          break;
        case 0x10: case 0x11: case 0x12: case 0x13: {
          const int size = src & 7;
          if (size != 0 && size != 1 && size != 3) return false;
          const int bits = size == 0 ? 8 : size == 1 ? 16 : 32;
          if (bits == 32 && dst >= 8) return false;
          const bool alt = src & 8, old_c = ccr & C;
          const uint32_t a = read(dst, bits), sign = 1u << (bits - 1);
          const bool left = op == 0x10 || op == 0x12;
          const bool carry = left ? (a & sign) != 0 : (a & 1) != 0;
          uint32_t r = left ? (a << 1) & mask(bits) : a >> 1;
          if (op == 0x11 && alt) r |= a & sign;
          if (op == 0x12) r |= (alt ? carry : old_c) ? 1 : 0;
          if (op == 0x13) r |= (alt ? carry : old_c) ? sign : 0;
          nz(r, bits);
          ccr = (ccr & ~C) | (carry ? C : 0);
          if (op == 0x10 && alt && ((a ^ r) & sign)) ccr |= V;
          write(dst, r, bits);
          break;
        }
        case 0x14: case 0x15: case 0x16:
        case 0x64: case 0x65: case 0x66: {
          const int bits = op < 0x60 ? 8 : 16;
          const uint32_t a = read(dst, bits), b = read(src, bits);
          const uint32_t r = (op & 15) == 4 ? a | b : (op & 15) == 5 ? a ^ b : a & b;
          write(dst, r, bits);
          nz(r, bits);
          break;
        }
        case 0x17: {
          const int size = src & 7;
          if (size != 0 && size != 1 && size != 3 && size != 5 && size != 7) return false;
          const int bits = size == 0 ? 8 : (size == 1 || size == 5) ? 16 : 32;
          if (bits == 32 && dst >= 8) return false;
          const uint32_t a = read(dst, bits);
          uint32_t r;
          if (size == 5 || size == 7) {
            const int narrow = bits / 2;
            r = a & mask(narrow);
            if ((src & 8) && (r & (1u << (narrow - 1)))) r |= mask(bits) ^ mask(narrow);
            nz(r, bits);
          } else if (src & 8) {
            r = arith(0, a, bits, true);
          } else {
            r = (~a) & mask(bits);
            nz(r, bits);
          }
          write(dst, r, bits);
          break;
        }
        case 0x50:
          write(dst, (read(dst, 16) & 255) * read(src, 8), 16);
          states = 14;
          break;
        case 0x52:
          if (dst >= 8) return false;
          write(dst, (read(dst, 32) & 65535) * read(src, 16), 32);
          states = 22;
          break;
        case 0x54:
          if (b != 0x70 || !access(er[7], 32, false)) return false;
          next = load(er[7], 32) & 0xFFFFFF;
          er[7] += 4;
          states = 10;
          break;
        case 0x55: case 0x5C: case 0x5D: case 0x5E: {
          if (op == 0x5C && b != 0) return false;
          if (op == 0x5D && (b & 0x8F)) return false;
          const uint32_t sp = er[7] - 4;
          if (!access(sp, 32, true)) return false;
          uint32_t target;
          if (op == 0x55) {
            target = next + (b < 128 ? b : b - 256);
            states = 8;
          } else if (op == 0x5C) {
            const uint32_t d = word(pc + 2);
            next = (pc + 4) & 0xFFFFFF;
            target = next + (d < 32768 ? d : d - 65536);
            states = 10;
          } else if (op == 0x5E) {
            target = (b << 16) | word(pc + 2);
            next = (pc + 4) & 0xFFFFFF;
            states = 10;
          } else {
            target = er[src & 7];
            states = 8;
          }
          er[7] = sp;
          store(sp, next, 32);
          if (op == 0x5D) target = er[src & 7];
          next = target & 0xFFFFFF;
          break;
        }
        case 0x58: {
          if (dst != 0) return false;
          const uint32_t d = word(pc + 2);
          next = (next + 2) & 0xFFFFFF;
          if (cond(src)) {
            next = (next + (d < 32768 ? d : d - 65536)) & 0xFFFFFF;
          }
          states = 6;
          break;
        }
        case 0x59:
          if ((b & 0x8F) != 0) return false;
          next = read(src, 32) & 0xFFFFFF;
          states = 4;
          break;
        case 0x5A:
          next = (b << 16) | word(pc + 2);
          states = 6;
          break;
        case 0x68: case 0x69: case 0x6C: case 0x6D:
        case 0x6E: case 0x6F: case 0x6A: case 0x6B: {
          const int bits = op & 1 ? 16 : 8, rn = src & 7;
          const bool to_memory = b & 128;
          uint32_t address = er[rn], update = 0;
          int update_reg = -1;
          states = 4;
          if (op == 0x6A || op == 0x6B) {
            const int mode = src & 7;
            if (mode == 0) {
              const uint32_t d = word(pc + 2);
              address = d < 32768 ? d : d | 0xFF0000;
              next = (pc + 4) & 0xFFFFFF;
              states = 6;
            } else if (mode == 2) {
              address = ((word(pc + 2) & 255) << 16) | word(pc + 4);
              next = (pc + 6) & 0xFFFFFF;
              states = 8;
            } else return false;
          } else if (op == 0x6C || op == 0x6D) {
            update_reg = rn;
            update = address + (to_memory ? uint32_t(-bits / 8) : uint32_t(bits / 8));
            if (to_memory) address = update;
            states = 6;
          } else if (op == 0x6E || op == 0x6F) {
            const uint32_t d = word(pc + 2);
            address += d < 32768 ? d : d - 65536;
            next = (pc + 4) & 0xFFFFFF;
            states = 6;
          }
          if (!move(address, dst, bits, to_memory, update_reg, update)) return false;
          break;
        }
        case 0x79: case 0x7A: {
          const int bits = op == 0x79 ? 16 : 32;
          if (src > 6 || (bits == 32 && dst >= 8)) return false;
          const uint32_t imm = bits == 16 ? word(pc + 2) :
                               (word(pc + 2) << 16) | word(pc + 4);
          const uint32_t a = read(dst, bits);
          uint32_t r;
          switch (src) {
            case 0: r = imm; nz(r, bits); break;
            case 1: r = arith(a, imm, bits, false); break;
            case 2: arith(a, imm, bits, true); r = a; break;
            case 3: r = arith(a, imm, bits, true); break;
            case 4: r = a | imm; nz(r, bits); break;
            case 5: r = a ^ imm; nz(r, bits); break;
            default: r = a & imm; nz(r, bits); break;
          }
          write(dst, r, bits);
          next = (pc + (bits == 16 ? 4 : 6)) & 0xFFFFFF;
          states = bits == 16 ? 4 : 6;
          break;
        }
        default: {
          // Keep register-bit decoding off the main dispatch table.
          if ((op & 0xFC) == 0x60 || (op & 0xFC) == 0x70) {
            if (op >= 0x70 && (b & 0x80)) return false;
            const uint32_t bit = op < 0x70 ? read(src, 8) & 7 : src;
            const uint32_t mask = 1u << bit, value = read(dst, 8);
            switch (op & 3) {
              case 0: write(dst, value | mask, 8); break;
              case 1: write(dst, value ^ mask, 8); break;
              case 2: write(dst, value & ~mask, 8); break;
              default: ccr = (ccr & ~Z) | ((value & mask) ? 0 : Z); break;
            }
          } else if (op == 0x67) {
            const uint32_t mask = 1u << (src & 7), value = read(dst, 8);
            const bool set = ((ccr & C) != 0) != ((b & 0x80) != 0);
            write(dst, set ? value | mask : value & ~mask, 8);
          } else if ((op & 0xFC) == 0x74) {
            const uint32_t bit = ((read(dst, 8) >> (src & 7)) & 1) ^ (src >> 3);
            const uint32_t carry = ccr & C;
            uint32_t result;
            switch (op & 3) {
              case 0: result = carry | bit; break;
              case 1: result = carry ^ bit; break;
              case 2: result = carry & bit; break;
              default: result = bit; break;
            }
            ccr = (ccr & ~C) | result;
          } else {
            return false;
          }
          break;
        }
      }
    }
    last_pc = pc;
    pc = next;
    states += wait_states;
    cycles += states;
    last_states = states;
    return true;
  }
};
static_assert(offsetof(Cpu, memory) == sizeof(uint32_t) * 14, "FFI layout mismatch");
}  // namespace

H8_EXPORT Cpu* h8_create() { return new (std::nothrow) Cpu{}; }
H8_EXPORT void h8_destroy(Cpu* cpu) { delete cpu; }
H8_EXPORT uint8_t* h8_memory(Cpu* cpu) { return cpu->memory; }
H8_EXPORT uint8_t* h8_banks(Cpu* cpu) { return cpu->banks; }
H8_EXPORT uint32_t* h8_dirty(Cpu* cpu) { return cpu->dirty; }

H8_EXPORT uint32_t h8_run(Cpu* cpu, uint32_t limit, uint32_t cycle_budget,
                          uint32_t fetch_extra, uint32_t data_extra) {
  cpu->fetch_extra = fetch_extra;
  cpu->data_extra = data_extra;
  cpu->cycles = 0;
  cpu->last_states = 0;
  cpu->allocation_barrier = 0;
  for (uint32_t i = 1; i <= cpu->dirty[0]; ++i) {
    cpu->dirty_flags[cpu->dirty[i]] = 0;
  }
  cpu->dirty[0] = 0;
  uint32_t steps = 0;
  while (steps < limit && cpu->cycles < cycle_budget && cpu->step()) ++steps;
  return steps;
}
