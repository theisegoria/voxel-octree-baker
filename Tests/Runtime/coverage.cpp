// Independent coverage oracle for triangulated OBJ fixtures and their v1
// surface bakes. No baker, runtime, SAT or Morton code is linked here.
// Slice each triangle against Z and Y slabs in double precision. The resulting
// convex polygon covers a contiguous span of X cells, including shared faces.
#include <algorithm>
#include <array>
#include <bit>
#include <cmath>
#include <cstdint>
#include <fstream>
#include <iomanip>
#include <iostream>
#include <memory>
#include <sstream>
#include <stdexcept>
#include <string>
#include <vector>

using point = std::array<double,3>;
using u32 = std::uint32_t;
using u64 = std::uint64_t;
void require(bool ok, const char *message) {
    if (!ok) throw std::runtime_error(message);
}
struct polygon {
    std::array<point,12> p;
    int n = 0;
    void add(point v) {
        require(n < int(p.size()), "unexpected polygon size");
        p[n++] = v;
    }
    polygon clip(int axis, double at, bool above) const {
        polygon out;
        if (n == 0) return out;
        point prev = p[n-1];
        auto inside = [&](point v) { return above ? v[axis] >= at : v[axis] <= at; };
        bool before = inside(prev);
        for (int i=0; i<n; ++i) {
            point v = p[i];
            bool now = inside(v);
            if (before != now) {
                double t = (at-prev[axis])/(v[axis]-prev[axis]);
                point q;
                for (int j=0; j<3; ++j) q[j]=prev[j]+t*(v[j]-prev[j]);
                q[axis]=at;
                out.add(q);
            }
            if (now) out.add(v);
            prev=v; before=now;
        }
        return out;
    }
    polygon slab(int k, int cell, double pad) const {
        return clip(k,cell-pad,true).clip(k,cell+1+pad,false);
    }
    std::pair<int,int> span(int k, int side, double pad) const {
        if (!n) return {0,-1};
        double a = p[0][k], b=a;
        for (int i=1;i<n;++i) {
            a=std::min(a,p[i][k]);
            b=std::max(b,p[i][k]);
        }
        return {std::max(0,int(std::ceil(a-pad))-1),std::min(side-1,int(std::floor(b+pad)))};
    }
};

enum { baked, exact, nearSurface, interior };
struct tile {
    u32 rows[32*32][4]{};
};
struct coverage {
    int depth=0, side=0;
    point origin{};
    double cell=0;
    u32 triangles=0, leaves=0;
    std::vector<std::unique_ptr<tile>> tiles;
    std::vector<u64> nodes;
    coverage(): tiles(32768) {}
    void mark(int x, int y, int z, int layer) {
        auto& ptr=tiles[(x>>5)+32*(y>>5)+1024*(z>>5)];
        if (!ptr) ptr=std::make_unique<tile>();
        ptr->rows[(y&31)+32*(z&31)][layer] |= u32(1)<<(x&31);
    }
    void visit(u32 slot,int d,int x,int y,int z) {
        require(slot<nodes.size(),"node offset outside table");
        u64 bits=nodes[slot];
        u32 offset=u32(bits>>32);
        int step=1<<(depth-1-d);
        for (int i=0;i<8;++i) {
            if (!(bits&(1<<i))) continue;
            int a=x+step*(i&1), b=y+step*((i>>1)&1), c=z+step*(i>>2);
            if (step==1) mark(a,b,c,baked);
            else visit(offset,d+1,a,b,c);
            ++offset;
        }
    }
    void load(const char* name) {
        static_assert(std::endian::native==std::endian::little);
        std::ifstream f(name,std::ios::binary);
        std::array<u32,32> h{};
        f.read(reinterpret_cast<char*>(h.data()),128);
        require(f && h[0]==0x424f5653 && h[1]==1 && h[2]==128 && h[3]>=1 && h[3]<=10,
                "expected a v1 SVOB file");
        depth=int(h[3]); side=1<<depth; triangles=h[14]; leaves=h[5];
        cell=std::bit_cast<float>(h[7]);
        for (int i=0;i<3;i++) origin[i]=std::bit_cast<float>(h[8+i]);
        require(cell>0 && std::isfinite(cell) && h[4]>0 && h[4]<160000000 && h[11]==128,"invalid geometry header");
        nodes.resize(h[4]);
        f.read(reinterpret_cast<char*>(nodes.data()),std::streamsize(nodes.size()*8));
        require(bool(f),"truncated node table");
        visit(0,0,0,0,0);
        nodes.clear(); nodes.shrink_to_fit();
    }
    void raster(const polygon& p,int layer,double pad) {
        auto [lo,hi]=p.span(2,side,pad);
        for (int z=lo;z<=hi;++z) {
            auto zs=p.slab(2,z,pad);
            auto [first,last]=zs.span(1,side,pad);
            for (int y=first;y<=last;++y) {
                auto row=zs.slab(1,y,pad);
                auto [x0,x1]=row.span(0,side,pad);
                for (int x=x0;x<=x1;++x) mark(x,y,z,layer);
            }
        }
    }
    void obj(const char* name) {
        std::ifstream f(name);
        require(bool(f),"cannot open OBJ");
        std::string line,kind;
        std::vector<point> positions;
        u32 count=0;
        while (std::getline(f,line)) {
            if (auto pos=line.find('#');pos!=std::string::npos) line.resize(pos);
            std::istringstream parts(line);
            if (!(parts>>kind)) continue;
            if (kind=="v") {
                point v;
                for (int i=0;i<3;i++) {
                    std::string word;
                    require(bool(parts>>word),"missing coordinate");
                    // The OBJ contract accepts binary32 coordinates. Do every
                    // subsequent transform and intersection in binary64.
                    v[i]=(double(std::stof(word))-origin[i])/cell;
                    require(std::isfinite(v[i]) && v[i]>-1 && v[i]<side+1,"source and bake do not match");
                }
                positions.push_back(v);
            } else if (kind=="f") {
                polygon p;
                int j;
                while (parts>>j) {
                    require(j>0 && size_t(j)<=positions.size(),"bad positive index");
                    p.add(positions[j-1]);
                }
                require(parts.eof() && p.n==3,"test fixture must contain plain triangles");
                ++count;
                raster(p,exact,1e-9);
                raster(p,interior,-1e-8);
                raster(p,nearSurface,0.00025);
            }
        }
        require(count==triangles && count>0,"triangle count mismatch");
    }
    int report() {
        u64 actual=0, target=0, missing=0, extra=0, far=0, deep=0;
        int examples=0;
        for (int i=0;i<int(tiles.size());i++) if (tiles[i]) {
            for (int row=0;row<1024;row++) {
                const u32* v=tiles[i]->rows[row];
                actual+=std::popcount(v[baked]); target+=std::popcount(v[exact]);
                u32 missed=v[exact]&~v[baked], outside=v[baked]&~v[nearSurface];
                missing+=std::popcount(missed);
                extra+=std::popcount(v[baked]&~v[exact]);
                far+=std::popcount(outside);
                deep+=std::popcount(v[interior]&~v[baked]);
                if ((missed|outside) && examples++<12) {
                    std::cerr << (missed ? "missing" : "outside") << ' '
                              << ((i&31)*32+std::countr_zero(missed|outside)) << ' '
                              << (((i>>5)&31)*32+(row&31)) << ' ' << ((i>>10)*32+(row>>5)) << '\n';
                }
            }
        }
        require(actual==leaves,"tree walk count disagrees with header");
        std::cout << "{\"triangles\":" << triangles << ",\"depth\":" << depth << ",\"cells\":" << actual
                  << ",\"exact\":" << target << ",\"missed\":" << missing << ",\"missed_interior\":" << deep
                  << ",\"extra\":" << extra << ",\"outside_0_00025\":" << far << "}\n";
        return missing==0 && far==0 ? 0 : 1;
    }
};
int main(int argc,char** argv) try {
    require(argc==3,"usage: coverage triangles.obj surface.svo");
    coverage c;
    c.load(argv[2]); c.obj(argv[1]);
    return c.report();
} catch(const std::exception& e) {
    std::cerr << e.what() << "\n";
    return 2;
}
