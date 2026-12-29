// Read one UTF-8 prompt per line. Use identical single-token decoding for both models.
#include <llama.h>
#include <algorithm>
#include <chrono>
#include <iostream>
#include <string>
int main(int argc, char** argv) {
    if (argc != 2) return 1;
    llama_backend_init();
    auto params = llama_model_default_params();
    params.n_gpu_layers = 0;
    auto m = llama_model_load_from_file(argv[1], params);
    if (!m) return 2;
    auto v = llama_model_get_vocab(m);
    auto p = llama_context_default_params();
    p.n_ctx = 256;
    p.n_threads = p.n_threads_batch = 1;
    auto c = llama_init_from_model(m, p);
    if (!c) return 3;
    std::string line;
    while (std::getline(std::cin, line)) {
        llama_kv_cache_clear(c);
        auto start = std::chrono::steady_clock::now();
        llama_token ids[256];
        int n = llama_tokenize(v, line.data(), line.size(), ids, 256, false, false);
        if (n <= 0) return 4;
        std::string text;
        for (int i = 0; i < 255; ++i) {
            if (llama_decode(c, llama_batch_get_one(ids+i, 1))) return 5;
            if (i+1 < n) continue;
            auto logits = llama_get_logits_ith(c,-1);
            auto next = std::max_element(logits, logits+llama_vocab_n_tokens(v))-logits;
            if (next == llama_vocab_eos(v)) break;
            char bytes[256];
            int len = llama_token_to_piece(v,next,bytes,sizeof(bytes),0,false);
            if (len < 0) return 6;
            text.append(bytes,len);
            ids[i+1] = next;
        }
        auto ms = std::chrono::duration<double,std::milli>(std::chrono::steady_clock::now()-start);
        std::cout << ms.count() << '\t' << text << '\n';
    }
    llama_free(c);
    llama_model_free(m);
}
