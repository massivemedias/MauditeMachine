// tuner-demucs : isolation par IA (Demucs v4 hybrid transformer, via demucs.cpp de sevagh, MIT).
// Usage : tuner-demucs <modele.bin> <entree.f32> <dossier_sortie> <threads>
//   entree.f32 = float32 stéréo entrelacé, 44,1 kHz.
//   Sortie : drums.f32, bass.f32, other.f32, vocals.f32 (même format), puis "DONE".
//   Avancement sur stdout : lignes "P 0.123".
#include "model.hpp"
#include "tensor.hpp"
#include <Eigen/Dense>
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <fstream>
#include <iostream>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

static const int SR = 44100;
static const int OVERLAP_SAMPLES = (int)std::floor(SR * 0.75f);

int main(int argc, const char **argv)
{
    if (argc != 5) {
        std::cerr << "Usage: " << argv[0] << " <model> <in.f32> <outdir> <threads>" << std::endl;
        return 2;
    }
    std::string modelPath = argv[1], inPath = argv[2], outDir = argv[3];
    int threads = std::max(1, std::atoi(argv[4]));

    std::ifstream in(inPath, std::ios::binary | std::ios::ate);
    if (!in) { std::cerr << "ERR input" << std::endl; return 3; }
    std::streamsize bytes = in.tellg();
    in.seekg(0);
    long total = (long)(bytes / (2 * sizeof(float)));
    if (total < 1) { std::cerr << "ERR empty" << std::endl; return 3; }
    std::vector<float> inter((size_t)total * 2);
    in.read(reinterpret_cast<char *>(inter.data()), (std::streamsize)total * 2 * sizeof(float));
    Eigen::MatrixXf audio(2, total);
    for (long i = 0; i < total; ++i) { audio(0, i) = inter[2 * i]; audio(1, i) = inter[2 * i + 1]; }
    inter.clear(); inter.shrink_to_fit();

    demucscpp::demucs_model model{};
    if (!demucscpp::load_demucs_model(modelPath, &model)) { std::cerr << "ERR model" << std::endl; return 4; }
    const int nb = model.is_4sources ? 4 : 6;
    std::cout << "P 0.000" << std::endl;

    // découpe en segments parallèles avec 0,75 s de recouvrement (comme demucs_mt de demucs.cpp)
    threads = (int)std::min<long>(threads, std::max<long>(1, total / (SR * 6)));
    const int segLen = (int)std::ceil((double)total / threads);
    std::vector<Eigen::MatrixXf> segs;
    for (int i = 0; i < threads; ++i) {
        long start = (long)i * segLen, end = std::min<long>(total, start + segLen);
        long len = end - start;
        Eigen::MatrixXf s = Eigen::MatrixXf::Zero(2, len + 2 * OVERLAP_SAMPLES);
        for (int k = 0; k < OVERLAP_SAMPLES; ++k) {
            long j = start - OVERLAP_SAMPLES + k;
            if (j >= 0) s.col(k) = audio.col(j);
        }
        s.block(0, OVERLAP_SAMPLES, 2, len) = audio.block(0, start, 2, len);
        for (int k = 0; k < OVERLAP_SAMPLES; ++k) {
            long j = end + k;
            if (j < total) s.col(OVERLAP_SAMPLES + len + k) = audio.col(j);
        }
        segs.push_back(std::move(s));
    }

    std::mutex mx;
    std::vector<float> prog(threads, 0.f);
    float lastShown = -1;
    std::vector<Eigen::Tensor3dXf> outs(threads);
    std::vector<std::thread> pool;
    for (int i = 0; i < threads; ++i) {
        pool.emplace_back([&, i]() {
            demucscpp::ProgressCallback cb = [&, i](float p, const std::string &) {
                std::lock_guard<std::mutex> g(mx);
                prog[i] = std::max(prog[i], p);
                float avg = 0; for (float v : prog) avg += v; avg /= threads;
                if (avg - lastShown >= 0.005f) { lastShown = avg; std::printf("P %.3f\n", avg * 0.97f); std::fflush(stdout); }
            };
            outs[i] = demucscpp::demucs_inference(model, segs[i], cb);
        });
    }
    for (auto &t : pool) t.join();

    // recollage en fondu sur les recouvrements
    std::vector<float> acc((size_t)nb * 2 * total, 0.f), wsum((size_t)total, 0.f);
    for (int i = 0; i < threads; ++i) {
        long start = (long)i * segLen;
        long len = segs[i].cols();
        for (long j = 0; j < len; ++j) {
            long g = start + j - OVERLAP_SAMPLES;
            if (g < 0 || g >= total) continue;
            float w = 1.f;
            if (j < OVERLAP_SAMPLES) w = (j + 1.f) / (OVERLAP_SAMPLES + 1.f);
            else if (j >= len - OVERLAP_SAMPLES) w = (len - j) / (OVERLAP_SAMPLES + 1.f);
            if (i == 0 && j < OVERLAP_SAMPLES) w = 1.f;
            if (i == threads - 1 && j >= len - OVERLAP_SAMPLES) w = 1.f;
            wsum[g] += w;
            for (int t = 0; t < nb; ++t)
                for (int c = 0; c < 2; ++c)
                    acc[((size_t)t * 2 + c) * total + g] += outs[i](t, c, j) * w;
        }
    }

    const char *names[] = {"drums", "bass", "other", "vocals", "guitar", "piano"};
    std::vector<float> buf((size_t)total * 2);
    for (int t = 0; t < nb; ++t) {
        for (long k = 0; k < total; ++k) {
            float w = wsum[k] > 0 ? wsum[k] : 1.f;
            buf[2 * k] = acc[((size_t)t * 2) * total + k] / w;
            buf[2 * k + 1] = acc[((size_t)t * 2 + 1) * total + k] / w;
        }
        std::ofstream o(outDir + "/" + names[t] + ".f32", std::ios::binary);
        o.write(reinterpret_cast<const char *>(buf.data()), (std::streamsize)buf.size() * sizeof(float));
        if (!o) { std::cerr << "ERR write" << std::endl; return 5; }
    }
    std::cout << "P 1.000" << std::endl << "DONE" << std::endl;
    return 0;
}
