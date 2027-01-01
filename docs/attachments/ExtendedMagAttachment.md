# ExtendedMagAttachment

**文件路径：** `classes/weapon/weaponattachments/magazines/extended_mag.gd`
**继承自：** `BaseAttachment`

## 功能概述

扩容弹匣配件。当前 `extra_capacity` 固定为 10 发，不从资源配置读取。装备后，`AttachmentManager` 汇总容量加成，`BaseWeapon` 以当前 `MagazineConfig.magazine_capacity` 为基准重算弹匣容量；卸下或更换配件时也会更新容量。

## 初始化

`_on_initialized()` 当前不做额外处理。实例使用脚本默认的 10 发加成。

## 信号（Signals）

无。

## 公开方法（Methods）

### `get_extra_capacity() -> int`

返回此弹匣的额外容量加成，供 `AttachmentManager` 汇总，并由 `BaseWeapon` 通知 `AmmoComponent` 更新容量。当前返回硬编码值 10。

## 依赖关系

- **依赖：**
  - `BaseAttachment` — 父类，提供配件基础生命周期与数据接口
- **被依赖：**
  - `AmmoComponent` — 调用 `get_extra_capacity()` 计算实际弹匣容量
  - `AttachmentManager` — 装备到武器的弹匣插槽

## 注意事项

- `extra_capacity` 当前固定为 10；不同扩容弹匣无法通过资源设置不同加成。
- 配件重量来自对应的 `AttachmentConfig.weight_kg`，不由本类单独计算。
- 装卸后容量会重算；缩容会截断超出新容量的弹匣尾部内容。
- 注释提到的可靠性差异不由本类实现；故障概率由枪机等配件配置处理。
