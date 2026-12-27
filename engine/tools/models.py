"""Seçim modellerini (select.rs) Google'ın DeepLab yayınından ONNX'e çevirir.

Kaynak: https://github.com/tensorflow/models/tree/master/research/deeplab
(Apache 2.0). Gerekenler: pip install tensorflow-cpu tf2onnx onnx
Kullanım: python models.py <çıktı klasörü>
"""
import io
import sys
import tarfile
import urllib.request

import numpy as np
import onnx
import tensorflow as tf
import tf2onnx
from onnx import numpy_helper

BASE = "https://storage.googleapis.com/download.tensorflow.org/models/"
MODELS = {
    "sky": "deeplabv3_mnv2_ade20k_train_2018_12_03",
    "person": "deeplabv3_mnv2_pascal_trainval_2018_01_29",
}
IN, OUT = "sub_7", "logits/semantic/BiasAdd"


def convert(name):
    data = urllib.request.urlopen(BASE + name + ".tar.gz").read()
    with tarfile.open(fileobj=io.BytesIO(data)) as t:
        pb = next(m for m in t.getmembers() if m.name.endswith("frozen_inference_graph.pb"))
        graph = tf.compat.v1.GraphDef.FromString(t.extractfile(pb).read())
    graph = tf.compat.v1.graph_util.extract_sub_graph(graph, [OUT])
    model, _ = tf2onnx.convert.from_graph_def(
        graph,
        input_names=[IN + ":0"],
        output_names=[OUT + ":0"],
        opset=13,
        shape_override={IN + ":0": [1, 513, 513, 3]},
        inputs_as_nchw=[IN + ":0"],
        outputs_as_nchw=[OUT + ":0"],
    )
    g = model.graph
    init = {i.name: numpy_helper.to_array(i) for i in g.initializer}
    for n in list(g.node):
        if n.op_type != "Resize":
            continue
        scale = init[n.input[2]]
        if (scale == 1).all():
            for k in g.node:
                k.input[:] = [n.input[0] if x == n.output[0] else x for x in k.input]
            g.node.remove(n)
        elif scale[2] < 2:
            # 65 -> 129: ölçek yuvarlanınca 128 çıkıyor; boyutu açıkça ver.
            g.initializer.append(numpy_helper.from_array(np.array([1, 256, 129, 129]), "boyut"))
            n.input[:] = [n.input[0], "", "", "boyut"]
    used = {x for n in g.node for x in n.input}
    for i in [i for i in g.initializer if i.name not in used]:
        g.initializer.remove(i)
    del g.value_info[:]
    onnx.checker.check_model(model, full_check=True)
    return model


if __name__ == "__main__":
    for short, name in MODELS.items():
        onnx.save(convert(name), f"{sys.argv[1]}/{short}.onnx")
