"""Build original static OBJ surfaces for deterministic Voxel coverage checks."""
import argparse
import base64
import json
import math
import random
import struct
from pathlib import Path

def add(a,b): return tuple(x+y for x,y in zip(a,b))
def sub(a,b): return tuple(x-y for x,y in zip(a,b))
def mul(v,t): return tuple(x*t for x in v)
def cross(a,b): return (a[1]*b[2]-a[2]*b[1],a[2]*b[0]-a[0]*b[2],a[0]*b[1]-a[1]*b[0])
def norm(v): return math.sqrt(sum(x*x for x in v))
def unit(v): return mul(v,1/norm(v))
def f32(v): return struct.unpack('<3f',struct.pack('<3f',*v))

class Scene:
    def __init__(self,f): self.f=f; self.vertices=0; self.triangles=0
    def vertex(self,p):
        self.vertices+=1
        self.f.write('v %.9g %.9g %.9g\n'%p)
        return self.vertices
    def face(self,a,b,c):
        self.triangles+=1
        self.f.write(f'f {a} {b} {c}\n')
    def triangle(self,a,b,c):
        self.face(self.vertex(a),self.vertex(b),self.vertex(c))

def knot(scene,segments,sides,links,skin):
    """Corrugated trefoils following a (2,3) torus knot. A second skin
    runs 3.1 mm inside the first, with the triangle winding reversed."""
    cos,sin,tau=math.cos,math.sin,math.tau
    for link in range(links):
        for inside in range(1+skin):
            base=scene.vertices+1
            for i in range(segments):
                u=tau*i/segments
                v=3*u+link*math.pi/links
                radial=2.73+1.23*cos(v)
                p=(radial*cos(2*u),1.23*sin(v),radial*sin(2*u))
                n=(cos(v)*cos(2*u),sin(v),cos(v)*sin(2*u))
                t=unit((-3.69*sin(v)*cos(2*u)-2*radial*sin(2*u),3.69*cos(v),
                        -3.69*sin(v)*sin(2*u)+2*radial*cos(2*u)))
                b=cross(t,n)
                for j in range(sides):
                    phi=tau*j/sides
                    r=0.18+0.043*cos(5*phi+21*u)+0.011*sin(39*u-2*phi)-0.0031*inside
                    scene.vertex(add(p,add(mul(n,r*cos(phi)),mul(b,r*sin(phi)))))
            for i in range(segments):
                for j in range(sides):
                    a=base+i*sides+j
                    b=base+i*sides+(j+1)%sides
                    c=base+(i+1)%segments*sides+(j+1)%sides
                    d=base+(i+1)%segments*sides+j
                    if inside: b,d=d,b
                    scene.face(a,b,c); scene.face(a,c,d)

def slivers(scene,total):
    """Long skew triangles spread across a deep grid, with subcell widths
    and a mix of exact, almost integer, and off-grid vertices."""
    rng=random.Random(0x37419f)
    r=rng.uniform
    cell=1/16
    # Establish the same origin and depth regardless of the triangle count.
    scene.triangle(mul((0.5,0.5,0.5),cell),mul((3,0.5,2),cell),mul((0.5,2,3),cell))
    for i in range(total):
        a=[r(530,990) for _ in range(3)]
        if i%3: a[i%3]=int(a[i%3])+rng.choice([0,1/16384,-1/16384])
        d=mul(unit(tuple(r(-1,1) for _ in range(3))),r(0.75,19))
        b=add(a,d)
        n=unit(cross(d,tuple(r(-1,1) for _ in range(3))))
        c=add(add(a,mul(d,r(0,1))),mul(n,10**r(-3.8,0.25)))
        aa,bb,cc=map(f32,(a,b,c))
        if norm(cross(sub(bb,aa),sub(cc,aa)))<1e-6: continue
        scene.triangle(mul(aa,cell),mul(bb,cell),mul(cc,cell))

def sheet(scene):
    """Parallel sheets with small gaps, folds and opposite normals."""
    s=math.sin
    for k in range(5):
        base=scene.vertices+1
        for i in range(161):
            for j in range(105):
                h=0.04*s(i*0.33)*s(j*0.12)+0.20*s(0.075*i+0.05*j)
                scene.vertex((0.043*i,h+0.007*k,0.046*j))
        for i in range(160):
            for j in range(104):
                a=base+105*i+j
                b,c,d=a+1,a+106,a+105
                if k%2: b,d=d,b
                scene.face(a,b,c); scene.face(c,d,a)

def write(folder,name,gen):
    path=folder/(name+'.obj')
    with path.open('x') as f:
        scene=Scene(f)
        gen(scene)
        print(name,scene.vertices,scene.triangles,flush=True)


def contacts(scene, rng, mode):
    """Three ways to hit a vertex of the grid far from the origin.

    The unit is 1/16 metre. All three inputs are designed for binary32.
    Use the same random stream across scenes so the corpus is stable.
    """
    def position(v):
        return mul(v, 1/16)

    scene.triangle(position((0.5, 0.5, 0.5)), position((1.5, 1.5, 0.5)),
                   position((1.5, 0.5, 1.5)))
    for _ in range(70_000):
        q = tuple(rng.randrange(608, 1008) for _ in range(3))
        if mode == 'Mid':
            # A grid corner lies midway along one edge.
            u = tuple(rng.randrange(-8192, 8192)/1024 for _ in range(3))
            a, b = add(q, u), sub(q, u)
            c = add(q, tuple(rng.randrange(-230, 230)/128 for _ in range(3)))
        else:
            # Place the centroid on a corner, then optionally move one
            # vertex by 1/16384 cell to produce actual interior crossings.
            u = tuple(rng.randrange(-3584, 3584)/1024 for _ in range(3))
            v = tuple(rng.randrange(-3584, 3584)/1024 for _ in range(3))
            if norm(cross(u, v)) < 0.001:
                continue
            a, b, c = add(q, u), add(q, v), sub(q, add(u, v))
            if mode == 'Near':
                c = add(c, (0, 0, 1/16384))
        scene.triangle(position(a), position(b), position(c))


def example(destination):
    """Low-poly three-colour variant for use in the native editor."""
    class Mesh:
        def __init__(self):
            self.points = []
            self.indices = []

        @property
        def vertices(self):
            return len(self.points)

        def vertex(self, p):
            self.points.append(f32(p))

        def face(self, a, b, c):
            self.indices.extend((a-1, b-1, c-1))

    mesh = Mesh()
    knot(mesh, 192, 16, 3, False)
    points = b''.join(struct.pack('<3f', *p) for p in mesh.points)
    indices = struct.pack('<%dH' % len(mesh.indices), *mesh.indices)
    data = points + indices
    count = len(mesh.indices)//3
    colors = [[0.05, 0.65, 0.56, 1], [1, 0.42, 0.06, 1], [0.36, 0.34, 0.96, 1]]
    payload = {
        'asset': {'version': '2.0', 'generator': 'Voxel Octree Baker'},
        'scene': 0, 'scenes': [{'nodes': [0]}], 'nodes': [{'mesh': 0}],
        'meshes': [{'name': 'Weave', 'primitives': [
            {'attributes': {'POSITION': 0}, 'indices': 1+i, 'material': i}
            for i in range(3)]}],
        'materials': [{'pbrMetallicRoughness': {
            'baseColorFactor': color, 'metallicFactor': 0, 'roughnessFactor': 0.55}}
            for color in colors],
        'buffers': [{'byteLength': len(data), 'uri':
                     'data:application/octet-stream;base64,' + base64.b64encode(data).decode('ascii')}],
        'bufferViews': [
            {'buffer': 0, 'byteOffset': 0, 'byteLength': len(points), 'target': 34962},
            {'buffer': 0, 'byteOffset': len(points), 'byteLength': len(indices), 'target': 34963}],
        'accessors': [
            {'bufferView': 0, 'componentType': 5126, 'type': 'VEC3',
             'count': len(mesh.points), 'min': list(map(min, zip(*mesh.points))),
             'max': list(map(max, zip(*mesh.points)))}] + [
            {'bufferView': 1, 'byteOffset': 2*i*count, 'componentType': 5123,
             'count': count, 'type': 'SCALAR'} for i in range(3)]
    }
    with destination.open('x', encoding='utf-8') as file:
        json.dump(payload, file, indent=2)
        file.write('\n')


if __name__=='__main__':
    parser=argparse.ArgumentParser()
    parser.add_argument('folder',type=Path)
    parser.add_argument('--large',action='store_true')
    parser.add_argument('--example-only',action='store_true')
    args=parser.parse_args()
    if args.example_only:
        example(args.folder/'Weave.gltf')
        raise SystemExit
    rng = random.Random(0x52abadde)
    for mode in ('Corner', 'Near', 'Mid'):
        write(args.folder, mode, lambda s: contacts(s, rng, mode))
    write(args.folder,'Trefoil',lambda s:knot(s,640,36,1,False))
    write(args.folder,'Pair',lambda s:knot(s,640,36,2,True))
    write(args.folder,'Layers',sheet)
    write(args.folder,'Needles',lambda s:slivers(s,34000))
    if args.large: write(args.folder,'Weave',lambda s:knot(s,1728,96,3,False))
