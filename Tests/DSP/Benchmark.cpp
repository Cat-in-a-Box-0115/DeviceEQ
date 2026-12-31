#include "../../Sources/DSP/DSP.h"
#include <algorithm>
#include <array>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <sys/resource.h>
#include <vector>

static int runScenario(int bands, int outputs, double sampleRate, int audioSeconds) {
    constexpr int blockFrames = 512;
    const int blocks = static_cast<int>(sampleRate * audioSeconds / blockFrames);
    DEQConfig c{};
    c.sampleRate = sampleRate;
    c.bandCount = bands;
    c.autoHeadroom = 1;
    for (int i = 0; i < bands; i++) {
        double freq = bands > 1 ? 20.0 * std::pow(1000.0, double(i) / (bands - 1)) : 1000.0;
        freq = std::min(freq, sampleRate * 0.45);
        c.bands[i] = {DEQ_PEAK, DEQ_STEREO, 1, freq, (i % 2 ? 1.5 : -1.5), 1.0};
    }
    std::vector<DEQEngine *> engines(outputs, nullptr);
    for (int o = 0; o < outputs; o++) {
        engines[o] = DEQCreate(sampleRate);
        if (!engines[o] || !DEQSetConfig(engines[o], &c)) {
            for (auto *e : engines)
                DEQDestroy(e);
            return 1;
        }
    }
    std::array<float, blockFrames * 2> templateBlock{};
    for (int f = 0; f < blockFrames; f++)
        templateBlock[2 * f] = templateBlock[2 * f + 1] =
            0.001f * std::sin(2.0 * 3.141592653589793 * 997.0 * f / sampleRate);
    // Warm up smoothing ramp so measurement reflects steady-state processing.
    std::array<float, blockFrames * 2> block = templateBlock;
    for (int o = 0; o < outputs; o++) {
        for (int w = 0; w < 8; w++) {
            block = templateBlock;
            DEQProcessInterleaved(engines[o], block.data(), blockFrames, 2);
        }
    }
    std::vector<double> times;
    times.reserve(blocks);
    for (int b = 0; b < blocks; b++) {
        block = templateBlock;
        auto begin = std::chrono::steady_clock::now();
        for (int o = 0; o < outputs; o++)
            DEQProcessInterleaved(engines[o], block.data(), blockFrames, 2);
        auto end = std::chrono::steady_clock::now();
        times.push_back(std::chrono::duration<double, std::micro>(end - begin).count());
    }
    for (auto *e : engines)
        DEQDestroy(e);
    double sum = 0;
    for (auto t : times)
        sum += t;
    std::sort(times.begin(), times.end());
    struct rusage usage{};
    getrusage(RUSAGE_SELF, &usage);
    double maxRssMB = double(usage.ru_maxrss) / (1024.0 * 1024.0);
    double deadlineUs = 1e6 * blockFrames / sampleRate;
    printf("{\"bands\":%d,\"outputs\":%d,\"channels\":2,\"sampleRate\":%.0f,\"blockFrames\":%d,"
           "\"audioSeconds\":%d,\"processingSeconds\":%.6f,\"estimatedOneCorePercent\":%.3f,"
           "\"p50BlockMicroseconds\":%.3f,\"p99BlockMicroseconds\":%.3f,\"maxBlockMicroseconds\":%.3f,"
           "\"bufferDeadlineMicroseconds\":%.3f,\"processPeakRssMB\":%.2f,"
           "\"scope\":\"DSP microbenchmark (no live Core Audio tap or UI process)\"}\n",
           bands, outputs, sampleRate, blockFrames, audioSeconds, sum / 1e6, sum / 1e6 / audioSeconds * 100.0,
           times[times.size() / 2], times[times.size() * 99 / 100], times.back(), deadlineUs, maxRssMB);
    return 0;
}

int main(int argc, char **argv) {
    if (argc == 4)
        return runScenario(std::atoi(argv[1]), std::atoi(argv[2]), std::atof(argv[3]), 120);
    struct Case {
        int bands;
        int outputs;
        double rate;
    };
    const Case cases[] = {
        {0, 1, 48000},  {10, 1, 48000}, {64, 1, 48000},
        {10, 2, 48000}, {64, 2, 48000}, {64, 1, 96000},
    };
    for (const auto &sc : cases) {
        if (runScenario(sc.bands, sc.outputs, sc.rate, 120) != 0)
            return 1;
    }
    return 0;
}
