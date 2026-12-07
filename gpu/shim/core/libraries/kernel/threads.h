// bbport: host threads that may call guest code (AvPlayer allocator callbacks).
// Each thread gets a guest TCB (GS base, TLS) from the C runtime before running.
#pragma once
#include <functional>
#include <mutex>
#include <stop_token>
#include <thread>
#include "common/types.h"

extern "C" void runtime_thread_attach_host(const char* name);

namespace Libraries::Kernel {
class Thread {
public:
    Thread() = default;
    ~Thread() { Stop(); }
    void Run(std::function<void(std::stop_token)>&& func) {
        std::jthread prev;
        {
            std::lock_guard lock(mutex);
            prev = std::move(thread);
            thread = std::jthread([func = std::move(func)](std::stop_token stop) {
                runtime_thread_attach_host("bb:hle");
                func(stop);
            });
        }
        if (prev.joinable()) {
            prev.request_stop();
            if (prev.get_id() == std::this_thread::get_id()) prev.detach();
            else prev.join();
        }
    }
    // A thread may stop its own Thread object (AvPlayer does); it detaches instead of joining.
    void Join() {
        std::jthread t;
        {
            std::lock_guard lock(mutex);
            if (!thread.joinable()) return;
            t = std::move(thread);
        }
        if (t.get_id() == std::this_thread::get_id()) t.detach();
        else t.join();
    }
    bool Joinable() const {
        std::lock_guard lock(mutex);
        return thread.joinable();
    }
    void Stop() {
        {
            std::lock_guard lock(mutex);
            if (thread.joinable()) thread.request_stop();
        }
        Join();
    }

private:
    mutable std::mutex mutex;
    std::jthread thread;
};
} // namespace Libraries::Kernel
