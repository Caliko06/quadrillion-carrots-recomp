#import <Foundation/Foundation.h>
#include <unistd.h>
int main(void) {
    @autoreleasepool {
        NSString *root = NSBundle.mainBundle.bundlePath.stringByDeletingLastPathComponent;
        NSString *run = [root stringByAppendingPathComponent:@"steam/run.sh"];
        if (chdir(root.fileSystemRepresentation)) return 1;
        freopen("build/fex/launch.log", "a", stderr);
        execl(run.fileSystemRepresentation, "run.sh", NULL);
        perror("steam/run.sh");
        return 1;
    }
}
