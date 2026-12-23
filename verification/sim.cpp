#include "Vsoc.h"
#include "verilated.h"
#include <cstdlib>
#include <fstream>
#include <iomanip>
#include <iostream>
#include <sstream>
#include <string>
#include <vector>
#include <unordered_map>
#include <cstdint>

int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv);
    Vsoc dut;
    std::ofstream trace;
    if (const char* path = std::getenv("SOC_TRACE")) {
        trace.open(path);
        if (!trace) return 1;
    }
    std::vector<unsigned> output;
    std::unordered_map<uint32_t,uint64_t> ddr;
    unsigned memory_delay = 0;
    uint64_t memory_result = 0;
    dut.ddr_ready = 1;
    dut.ddr_error = 0;
    const bool stall_tx = std::getenv("SOC_TX_STALL") != nullptr;
    unsigned tick_count = 0;
    auto tick = [&]() {
        if (stall_tx) dut.tx_ready = (tick_count++ % 8) >= 3;
        dut.clk = 0;
        dut.ddr_response = memory_delay == 1;
        dut.ddr_rdata = memory_result;
        if (memory_delay) --memory_delay;
        dut.eval();
        if (dut.ddr_request) {
            if (memory_delay || dut.ddr_response) std::abort();
            auto& word = ddr[dut.ddr_address >> 3];
            if (dut.ddr_write) {
                for (unsigned byte = 0; byte < 8; ++byte) {
                    if ((dut.ddr_mask >> byte) & 1) {
                        const uint64_t select = uint64_t{255} << (byte * 8);
                        word = (word & ~select) | (dut.ddr_wdata & select);
                    }
                }
            }
            memory_result = word;
            memory_delay = 5;
        }
        if (dut.tx_valid && dut.tx_ready) output.push_back(dut.tx_data);
        dut.clk = 1;
        dut.eval();
        if (trace.is_open() && dut.trace_valid)
            trace << std::hex << dut.trace_pc << ' ' << dut.trace_insn
                  << ' ' << unsigned(dut.trace_trap) << ' '
                  << unsigned(dut.trace_rd) << ' ' << dut.trace_data << ' '
                  << unsigned(dut.trace_privilege) << ' ' << unsigned(dut.trace_memory) << ' '
                  << dut.trace_address << ' ' << unsigned(dut.trace_mask) << ' '
                  << dut.trace_store_data << '\n';
    };
    dut.reset = 1;
    dut.tx_ready = 1;
    dut.rx_valid = dut.rx_error = 0;
    for (int count = 0; count < 8; count++) tick();
    dut.reset = 0;
    std::string line;
    while (std::getline(std::cin, line)) {
        std::istringstream request(line);
        std::string operation;
        request >> operation;
        if (operation == "step") {
            unsigned cycles;
            if (!(request >> cycles)) return 2;
            for (unsigned i = 0; i < cycles; i++) tick();
        } else if (operation == "send") {
            unsigned byte;
            while (request >> std::hex >> byte) {
                dut.rx_valid = 1;
                dut.rx_data = byte;
                tick();
                dut.rx_valid = 0;
                for (unsigned i = 0; i < 31; i++) tick();
            }
        } else if (operation == "preload") {
            uint32_t address;
            std::string path;
            if (!(request >> std::hex >> address >> std::quoted(path))) return 2;
            std::ifstream input(path, std::ios::binary);
            if (!input || address >= 0x10000000) return 2;
            for (int byte; (byte = input.get()) != EOF; ++address) {
                if (address >= 0x10000000) return 2;
                unsigned shift = (address & 7) * 8;
                uint64_t& word = ddr[address >> 3];
                word = (word & ~(uint64_t{255} << shift)) | (uint64_t(byte) << shift);
            }
        } else return 2;
        for (unsigned byte : output)
            std::cout << std::hex << std::setfill('0') << std::setw(2) << byte;
        std::cout << std::endl;
        output.clear();
    }
    dut.final();
}
