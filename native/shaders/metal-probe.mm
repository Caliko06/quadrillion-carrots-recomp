#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

#include <fstream>
#include <iostream>
#include <iterator>
#include <string>

#include "hlslcc.h"

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc != 3) {
            std::cerr << "usage: metal-probe input.dxbc output.metal\n";
            return 2;
        }
        std::ifstream input(argv[1], std::ios::binary);
        std::string dxbc((std::istreambuf_iterator<char>(input)),
                         std::istreambuf_iterator<char>());
        if (dxbc.size() < 32 || dxbc.compare(0, 4, "DXBC") != 0) {
            return 2;
        }
        HLSLccSamplerPrecisionInfo precision;
        HLSLccReflection reflection;
        GLSLCrossDependencyData dependencies;
        GLSLShader shader{};
        const unsigned flags = HLSLCC_FLAG_INOUT_SEMANTIC_NAMES |
                               HLSLCC_FLAG_KEEP_VARYING_LOCATIONS;
        if (!TranslateHLSLFromMem(dxbc.data(), flags, LANG_METAL, nullptr,
                                  &dependencies, precision, reflection, &shader)) {
            return 3;
        }
        std::ofstream output(argv[2]);
        output << shader.sourceCode;
        output.close();
        if (!output) {
            return 2;
        }
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        if (!device) {
            return 4;
        }
        NSError *error = nil;
        NSString *source = [[NSString alloc] initWithBytes:shader.sourceCode.data()
                                                    length:shader.sourceCode.size()
                                                  encoding:NSUTF8StringEncoding];
        id<MTLLibrary> library = [device newLibraryWithSource:source options:nil error:&error];
        if (!library) {
            std::cerr << (error ? error.localizedDescription.UTF8String : "invalid MSL") << '\n';
            return 5;
        }
        for (NSString *name in library.functionNames) {
            std::cout << name.UTF8String << '\n';
        }
    }
}
