#if defined(B2C_USE_MODULES) && B2C_USE_MODULES
import std;
#else
#include <iostream>
#include <print>
#include <string>
#include <vector>
#endif

int main()
{
    std::println("Hello from the B2Course C++23 Playground!");
    return 0;
}
